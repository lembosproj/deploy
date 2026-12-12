using Lembos.Deploy.Walkthrough;
using Microsoft.Playwright;

namespace Lembos.Deploy.Upgrade;

/// <summary>Headless Chrome, for what only a browser shows: signing in, and a session kept across the upgrade.</summary>
internal sealed class Browser : IAsyncDisposable
{
    private readonly IPlaywright _playwright;
    private readonly IBrowser _browser;

    private Browser(IPlaywright playwright, IBrowser browser)
    {
        _playwright = playwright;
        _browser = browser;
    }

    public static async Task<Browser> LaunchAsync()
    {
        var playwright = await Playwright.CreateAsync();
        var browser = await playwright.Chromium.LaunchAsync(new BrowserTypeLaunchOptions
        {
            Channel = Environment.GetEnvironmentVariable("WALKTHROUGH_BROWSER_CHANNEL") ?? "chrome",
            Headless = Environment.GetEnvironmentVariable("WALKTHROUGH_HEADED") is null
        });

        return new Browser(playwright, browser);
    }

    /// <summary>A context signed in to the Portal as the administrator, with their password.</summary>
    public async Task<IBrowserContext> SignedInAsync(Quickstart quickstart)
    {
        var context = await _browser.NewContextAsync();
        var refused = await SignInAsync(await context.NewPageAsync(), quickstart.AdminPassword);

        if (refused is not null)
            Assert.Fail(refused);

        return context;
    }

    /// <summary>
    /// Why the cookies saved before the upgrade no longer open the Portal; null where they still do.
    /// </summary>
    /// <remarks>
    /// The Portal's cookie, or Identity's behind it, has to be read back: either one is sealed with keys the
    /// installation keeps, so a browser sent to the sign-in page means those keys were lost.
    /// </remarks>
    public async Task<string?> SessionLostAsync(string storageState)
    {
        await using var context = await _browser.NewContextAsync(new BrowserNewContextOptions { StorageStatePath = storageState });
        var page = await context.NewPageAsync();
        await page.GotoAsync(Quickstart.Portal);
        await page.WaitForTimeoutAsync(3000);

        return page.Url.Contains(Quickstart.Identity, StringComparison.Ordinal)
            ? $"The browser's session from before the upgrade no longer opens the Portal: it was sent to sign in again, at {page.Url}."
            : null;
    }

    /// <summary>Why the administrator cannot sign in with their password now; null where they can.</summary>
    public async Task<string?> PasswordRefusedAsync(Quickstart quickstart)
    {
        await using var context = await _browser.NewContextAsync();
        return await SignInAsync(await context.NewPageAsync(), quickstart.AdminPassword);
    }

    public async ValueTask DisposeAsync()
    {
        await _browser.DisposeAsync();
        _playwright.Dispose();
    }

    private static async Task<string?> SignInAsync(IPage page, string password)
    {
        await page.GotoAsync(Quickstart.Portal);
        await page.WaitForURLAsync(url => url.Contains(Quickstart.Identity, StringComparison.Ordinal));
        await page.GetByLabel("Email address").FillAsync(Quickstart.AdminEmail);
        await page.GetByLabel("Password").FillAsync(password);
        await page.GetByRole(AriaRole.Button, new PageGetByRoleOptions { Name = "Log in", Exact = true }).ClickAsync();

        try
        {
            await page.WaitForURLAsync(url => url.TrimEnd('/') == Quickstart.Portal, new PageWaitForURLOptions { Timeout = 30_000 });
            return null;
        }
        catch (TimeoutException)
        {
            return $"The administrator could not sign in with their password: the browser stayed at {page.Url}.";
        }
    }
}
