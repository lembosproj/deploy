using Microsoft.Playwright;

namespace Lembos.Deploy.Walkthrough;

/// <summary>
/// One signed-in browser on the Portal, and the moves every step of the walkthrough is made of: going somewhere and
/// letting it settle, choosing in a select, picking in an autocomplete, finishing a sheet, and capturing a screen.
/// </summary>
/// <remarks>
/// Headless Chrome at the size lembos.dev's screenshots are (1747×1314). A screen is captured twice, in the Portal's
/// light theme and its dark one, set through its own toggle: the Portal keeps its theme in a cookie and ignores the
/// system's, so emulating <c>prefers-color-scheme</c> would capture the same page twice.
/// </remarks>
internal sealed class Portal : IAsyncDisposable
{
    private readonly IPlaywright _playwright;
    private readonly IBrowser _browser;

    private Portal(IPlaywright playwright, IBrowser browser, IBrowserContext context, IPage page, string shots)
    {
        _playwright = playwright;
        _browser = browser;
        Context = context;
        Page = page;
        Shots = shots;
    }

    public IBrowserContext Context { get; }

    public IPage Page { get; }

    /// <summary>Where screens are written, as <c>&lt;name&gt;-light.png</c> and <c>&lt;name&gt;-dark.png</c>.</summary>
    public string Shots { get; }

    /// <summary>The sheet open on the page.</summary>
    public ILocator Sheet => Page.GetByRole(AriaRole.Dialog);

    public static async Task<Portal> SignInAsync(Quickstart quickstart, string shots)
    {
        Directory.CreateDirectory(shots);

        var playwright = await Playwright.CreateAsync();
        var browser = await playwright.Chromium.LaunchAsync(new()
        {
            Channel = Environment.GetEnvironmentVariable("WALKTHROUGH_BROWSER_CHANNEL") ?? "chrome",
            Headless = Environment.GetEnvironmentVariable("WALKTHROUGH_HEADED") is null
        });

        var context = await browser.NewContextAsync(new() { ViewportSize = new() { Width = 1747, Height = 1314 } });
        var page = await context.NewPageAsync();
        var portal = new Portal(playwright, browser, context, page, shots);

        // Signed in once: Identity limits interactive sign-ins, and every step after this runs as the administrator.
        await page.GotoAsync(Quickstart.Portal);
        await page.WaitForURLAsync(url => url.Contains(Quickstart.Identity, StringComparison.Ordinal));
        await page.GetByLabel("Email address").FillAsync(Quickstart.AdminEmail);
        await page.GetByLabel("Password").FillAsync(quickstart.AdminPassword);
        await page.GetByRole(AriaRole.Button, new() { Name = "Log in", Exact = true }).ClickAsync();
        await page.WaitForURLAsync(url => url.TrimEnd('/') == Quickstart.Portal, new() { Timeout = 30_000 });
        await portal.SettleAsync();

        return portal;
    }

    /// <summary>A browser context of its own, signed in as nobody — for what somebody other than the administrator does.</summary>
    public Task<IBrowserContext> SignedOutAsync() =>
        _browser.NewContextAsync(new() { ViewportSize = new() { Width = 1747, Height = 1314 } });

    /// <summary>A Portal page — a path, with its tab and its open sheet in the query — once it has settled.</summary>
    public async Task GoAsync(string path, int settle = 1500)
    {
        // A page load the ingress or a busy Portal answers with an error is asked for again: the walkthrough is not
        // testing a request that happened to land while a pod was busy.
        for (var attempt = 1; ; attempt++)
        {
            try
            {
                await Page.GotoAsync($"{Quickstart.Portal}{path}");
                break;
            }
            catch (PlaywrightException) when (attempt < 4)
            {
                await Page.WaitForTimeoutAsync(3000);
            }
        }

        await SettleAsync(settle);
    }

    /// <summary>Lets a Blazor page finish: its network quiet, then a moment for the render that follows.</summary>
    public async Task SettleAsync(int milliseconds = 1200)
    {
        try
        {
            await Page.WaitForLoadStateAsync(LoadState.NetworkIdle, new() { Timeout = 10_000 });
        }
        catch (TimeoutException)
        {
            // A page holding a connection open never goes idle; the pause below is what it gets instead.
        }

        await Page.WaitForTimeoutAsync(milliseconds);
    }

    /// <summary>The visible text of the page, or of <paramref name="selector"/>, on one line.</summary>
    public async Task<string> TextAsync(string selector = "body") =>
        Flatten(await Page.Locator(selector).First.InnerTextAsync());

    public static string Flatten(string text) => string.Join(" | ", text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));

    /// <summary>A MudBlazor select, found by its label, set to the option reading <paramref name="option"/>.</summary>
    public async Task ChooseAsync(ILocator scope, string label, string option)
    {
        await scope.Locator($"div.mud-select:has(label:text-is(\"{label}\"))").First.ClickAsync();
        await OptionAsync(option);
    }

    /// <summary>A MudBlazor select found by the accessible name of its input, for one with no visible label.</summary>
    public async Task ChooseByNameAsync(ILocator scope, string name, string option)
    {
        await scope.Locator($"div.mud-select:has([aria-label=\"{name}\"])").First.ClickAsync();
        await OptionAsync(option);
    }

    /// <summary>An autocomplete, typed into until the option reading <paramref name="option"/> is offered, and picked.</summary>
    public async Task PickAsync(ILocator scope, string label, string typed, string option)
    {
        var field = scope.GetByLabel(label, new() { Exact = true });
        await field.ClickAsync();

        if (typed.Length > 0)
            await field.PressSequentiallyAsync(typed, new() { Delay = 50 });

        await Page.WaitForTimeoutAsync(1000);
        await OptionAsync(option);
    }

    private async Task OptionAsync(string option)
    {
        await Page.WaitForTimeoutAsync(400);
        await Page.Locator(".mud-popover-open .mud-list-item", new() { HasText = option }).First.ClickAsync();
        await Page.WaitForTimeoutAsync(500);
    }

    /// <summary>Clicks a sheet's confirming act and fails with what the sheet says where it stays open.</summary>
    public async Task ConfirmAsync(string act, int settle = 1500)
    {
        await Sheet.GetByRole(AriaRole.Button, new() { Name = act, Exact = true }).Last.ClickAsync();
        await SettleAsync(settle);

        if (await Sheet.CountAsync() > 0)
            Assert.Fail($"'{act}' left its sheet open: {Flatten(await Sheet.First.InnerTextAsync())}");
    }

    /// <summary>Clicks a sheet's act that keeps working after the click — a check the worker makes — and lets it start.</summary>
    public async Task ActAsync(string act, int settle = 2000)
    {
        await Sheet.GetByRole(AriaRole.Button, new() { Name = act, Exact = true }).Last.ClickAsync();
        await SettleAsync(settle);
    }

    /// <summary>The page's first link whose address contains <paramref name="href"/> and reads <paramref name="text"/>.</summary>
    public async Task<string> LinkAsync(string list, string text, string href)
    {
        await GoAsync(list);
        var link = Page.Locator($"a[href*=\"{href}\"]", new() { HasText = text }).First;
        return (await link.GetAttributeAsync("href"))!;
    }

    /// <summary>Asks the page again until <paramref name="done"/> holds of <paramref name="selector"/>'s text, and returns it.</summary>
    public async Task<string> UntilAsync(string path, Func<string, bool> done, string what, int attempts = 30, string selector = "body")
    {
        var text = string.Empty;

        for (var attempt = 0; attempt < attempts; attempt++)
        {
            await GoAsync(path, 1000);
            text = await TextAsync(selector);

            if (done(text))
                return text;

            await Page.WaitForTimeoutAsync(3000);
        }

        Assert.Fail($"{what} did not happen. The page read: {text[..Math.Min(text.Length, 600)]}");
        return text;
    }

    /// <summary>The screen as it stands, in both themes.</summary>
    public async Task ShotAsync(string name, bool fullPage = false)
    {
        foreach (var mode in new[] { "Light", "Dark" })
        {
            await ThemeAsync(mode);
            await Page.WaitForTimeoutAsync(500);
            await Page.ScreenshotAsync(new() { Path = PathOf(name, mode), FullPage = fullPage });
        }
    }

    public string PathOf(string name, string mode) => Path.Combine(Shots, $"{name}-{mode.ToLowerInvariant()}.png");

    /// <summary>Sets the Portal's theme through its toggle, whose label names the mode it is in.</summary>
    private async Task ThemeAsync(string mode)
    {
        for (var attempt = 0; attempt < 4; attempt++)
        {
            var toggle = Page.Locator("button[aria-label^=\"Theme:\"]").First;

            if ((await toggle.GetAttributeAsync("aria-label") ?? string.Empty).StartsWith($"Theme: {mode}", StringComparison.Ordinal))
                return;

            // From script rather than a pointer: an open sheet's overlay sits over the toggle and takes the click.
            await toggle.EvaluateAsync("button => button.click()");
            await Page.WaitForTimeoutAsync(400);
        }

        Assert.Fail($"The Portal's theme could not be set to {mode}.");
    }

    public async ValueTask DisposeAsync()
    {
        await Context.DisposeAsync();
        await _browser.DisposeAsync();
        _playwright.Dispose();
    }
}
