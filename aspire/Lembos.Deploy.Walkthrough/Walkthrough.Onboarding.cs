using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Playwright;

namespace Lembos.Deploy.Walkthrough;

public sealed partial class Walkthrough
{
    private const string AdaEmail = "ada@northwind.example";

    /// <summary>The built-in Execution Agent, whose reach the first screen after the home page shows.</summary>
    private const string ExecutionAgent = "/organization/service-accounts/00000000-0000-0000-0000-000000000006";

    // ── Onboarding ──

    private async Task OnboardAsync()
    {
        await _portal.GoAsync("/");
        await _portal.ShotAsync("walkthrough-home");

        // The machine that runs everything reaches the whole organisation from the start, so a fresh install can act.
        await _portal.GoAsync($"{ExecutionAgent}?tab=reach");
        StringAssert.Contains(await _portal.TextAsync("[role=tabpanel]"), "The whole organisation");
        await _portal.ShotAsync("walkthrough-agent-reach");

        await _portal.GoAsync("/organization/users?dialog=invite");
        await _portal.Sheet.GetByLabel("Name").FillAsync("Ada Lovelace");
        await _portal.Sheet.GetByLabel("Email").FillAsync(AdaEmail);
        await _portal.Sheet.GetByLabel("Description").FillAsync("Checkout engineer.");
        await _portal.ShotAsync("walkthrough-invite");
        await _portal.ConfirmAsync("Invite", 2000);
        StringAssert.Contains(await _portal.TextAsync("table"), "Ada Lovelace");
        await _portal.ShotAsync("walkthrough-users-invited");

        await AcceptInvitationAsync();
        await TeamAsync();
    }

    /// <summary>Ada's step, not the administrator's: from the email MailPit caught, in a browser signed in as nobody.</summary>
    private async Task AcceptInvitationAsync()
    {
        using var http = new HttpClient { BaseAddress = new Uri(_quickstart.MailPit) };

        string? id = null;

        for (var attempt = 0; attempt < 20 && id is null; attempt++)
        {
            var messages = await http.GetFromJsonAsync<JsonElement>("api/v1/messages");
            id = messages.GetProperty("messages").EnumerateArray()
                .FirstOrDefault(message => message.GetProperty("To")[0].GetProperty("Address").GetString() == AdaEmail) is { ValueKind: JsonValueKind.Object } found
                ? found.GetProperty("ID").GetString()
                : null;

            if (id is null)
                await Task.Delay(1000);
        }

        Assert.IsNotNull(id, $"No invitation reached {AdaEmail} in MailPit.");

        var text = (await http.GetFromJsonAsync<JsonElement>($"api/v1/message/{id}")).GetProperty("Text").GetString()!;
        var link = Regex.Match(text, $@"https://{Regex.Escape(Quickstart.Identity)}/account/accept-invite\S+").Value;

        await using var context = await _portal.SignedOutAsync();
        var page = await context.NewPageAsync();

        // MailPit follows the system's scheme, so each is emulated and the message loaded again under it.
        foreach (var (mode, scheme) in new[] { ("Light", ColorScheme.Light), ("Dark", ColorScheme.Dark) })
        {
            await page.EmulateMediaAsync(new PageEmulateMediaOptions { ColorScheme = scheme });
            await page.GotoAsync($"{_quickstart.MailPit}/view/{id}");
            await page.WaitForTimeoutAsync(800);
            await page.ScreenshotAsync(new PageScreenshotOptions
            {
                Path = _portal.PathOf("walkthrough-invite-email", mode),
                Clip = new Clip { X = 435, Y = 60, Width = 1300, Height = 570 }
            });
        }

        // Identity's pages keep the theme as the Portal does, in its layout cookie, and this one has no toggle of its own.
        foreach (var (mode, value) in new[] { ("Dark", 2), ("Light", 1) })
        {
            var state = Convert.ToBase64String(Encoding.UTF8.GetBytes(
                JsonSerializer.Serialize(new { SystemDarkMode = false, ThemeMode = value, DrawerOpen = (bool?)null })));

            await context.AddCookiesAsync([new Cookie { Name = ".Lembos.LayoutState", Value = Uri.EscapeDataString(state), Domain = Quickstart.Identity, Path = "/" }]);
            await page.GotoAsync(link);
            await page.WaitForTimeoutAsync(600);

            var card = (await page.Locator(".mud-paper").First.BoundingBoxAsync())!;
            await page.ScreenshotAsync(new PageScreenshotOptions
            {
                Path = _portal.PathOf("walkthrough-accept-invite", mode),
                Clip = new Clip { X = card.X - 40, Y = card.Y - 40, Width = card.Width + 80, Height = card.Height + 80 }
            });
        }

        // Ada's own password, made here and forgotten: nothing after this signs in as her.
        var password = $"{Convert.ToBase64String(RandomNumberGenerator.GetBytes(18))}aA1!";
        await page.Locator("input[name=\"Input.Password\"]").FillAsync(password);
        await page.Locator("input[name=\"Input.ConfirmPassword\"]").FillAsync(password);
        await page.GetByRole(AriaRole.Button, new PageGetByRoleOptions { NameRegex = new Regex("activate account", RegexOptions.IgnoreCase) }).ClickAsync();
        await page.WaitForTimeoutAsync(1500);

        StringAssert.Contains(await page.Locator("body").InnerTextAsync(), "has been activated");
    }

    private async Task TeamAsync()
    {
        await _portal.GoAsync("/organization/groups?dialog=new");
        await _portal.Sheet.GetByLabel("Name").FillAsync("Checkout Squad");
        await _portal.Sheet.GetByLabel("Description").FillAsync("Owns the storefront's checkout: the cart and the payment flow.");
        await _portal.ShotAsync("walkthrough-new-group");
        await _portal.ConfirmAsync("Create");

        var group = await _portal.LinkAsync("/organization/groups", "Checkout Squad", "/organization/groups/");

        // The administrator joins too: what the squad owns is reached through its members, and the rest of the
        // walkthrough acts on it as the administrator.
        foreach (var person in new[] { "Ada", "Global" })
        {
            await _portal.GoAsync($"{group}?tab=members&dialog=add-member");
            await _portal.PickAsync(_portal.Sheet, "Person", person, person);

            if (person == "Ada")
                await _portal.ShotAsync("walkthrough-add-member");

            await _portal.ConfirmAsync("Add");
        }

        await _portal.GoAsync($"{group}?tab=members");
        var members = await _portal.TextAsync("table");
        StringAssert.Contains(members, "Ada Lovelace");
        StringAssert.Contains(members, "Global Admin");
        await _portal.ShotAsync("walkthrough-group-members");
    }

    // ── The execution target ──

    private async Task RegisterTargetAsync()
    {
        await _portal.GoAsync("/platform/execution-targets?dialog=register");
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Namespace").First.FillAsync("platform");
        await sheet.GetByLabel("Name", new LocatorGetByLabelOptions { Exact = true }).First.FillAsync("aws-nonproduction");
        await _portal.ChooseAsync(sheet, "Type", "AWS account");
        await _portal.Page.WaitForTimeoutAsync(800);
        await sheet.GetByLabel("Account id").FillAsync(Quickstart.AccountId);
        await _portal.PickAsync(sheet, "Owner", string.Empty, "Platform");

        // The platform reaches the account as a role in it, which its own role is allowed to assume: no key to keep.
        await _portal.ChooseAsync(sheet, "Credential", "New credential");
        await _portal.Page.WaitForTimeoutAsync(800);
        await sheet.GetByLabel("Namespace").Last.FillAsync("platform");
        await sheet.GetByLabel("Name", new LocatorGetByLabelOptions { Exact = true }).Last.FillAsync("aws-role");
        await _portal.ChooseAsync(sheet, "Authenticates with", "Role");
        await sheet.GetByLabel("Role ARN").FillAsync(Quickstart.RoleArn);
        await sheet.GetByLabel("Description").Last.FillAsync(
            "The account the lab's emulator plays. Non-production work lands here: the sandbox is built in it.");
        await _portal.ShotAsync("walkthrough-register-target");
        await _portal.ConfirmAsync("Register", 2000);

        var target = new Uri(_portal.Page.Url).AbsolutePath;
        await _portal.UntilAsync(target, text => text.Contains("Reachable", StringComparison.Ordinal) && !text.Contains("Checking", StringComparison.Ordinal),
            "The target's first check");
        await _portal.ShotAsync("walkthrough-target");
    }
}
