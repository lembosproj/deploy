using System.Text.Json;
using System.Text.RegularExpressions;
using k8s;
using Microsoft.Playwright;

namespace Lembos.Deploy.Walkthrough;

public sealed partial class Walkthrough
{
    private const string EnvironmentName = "northwind/dev";
    private const string Slot = "eu-west";

    /// <summary>
    /// Northwind's cart-service build 1.1.0 — its image's digest and the commit it was built from, as the apps release
    /// published them. A build is recorded by the pipeline that made it; the walkthrough stands in for that pipeline.
    /// </summary>
    private const string CartServiceDigest = "sha256:c2cff00b59d5489b950f272e4ac0abe3c83ff916e8cddba2c732c3f5f1c8f137";
    private const string CartServiceCommit = "bc7f7295c346c0cfeb7957253cf2d42c0d49f7a1";

    private string _environment = null!;

    /// <summary>A binding's field, read from one of a resource's outputs.</summary>
    private sealed record Binding(string Key, (string Field, string Resource, string Output)[] Fields);

    // ── northwind/dev ──

    private async Task EnvironmentAsync()
    {
        await _portal.GoAsync("/platform/environments?dialog=new");
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Namespace").FillAsync("northwind");
        await sheet.GetByLabel("Name", new() { Exact = true }).FillAsync("dev");
        await _portal.ChooseAsync(sheet, "Stage", "Development");
        await _portal.ChooseAsync(sheet, "Type", "Shared");
        await _portal.PickAsync(sheet, "Owner", string.Empty, "Platform");
        await sheet.GetByLabel("Description").FillAsync("Where Northwind's teams try their work on the shared cluster before it goes anywhere else.");
        await _portal.ShotAsync("walkthrough-new-environment");

        // Creating lands on the environment with its first version's sheet open, so this one is not "confirmed".
        await sheet.GetByRole(AriaRole.Button, new() { Name = "Create", Exact = true }).ClickAsync();
        await _portal.Page.WaitForURLAsync(new Regex("/platform/environments/[0-9a-f-]{36}"));
        await _portal.SettleAsync(2000);
        _environment = new Uri(_portal.Page.Url).AbsolutePath;

        await _portal.GoAsync($"{_environment}?tab=versions&dialog=new-version");
        sheet = _portal.Sheet;
        await sheet.GetByLabel("Version tag").FillAsync("1.0.0");
        await _portal.ChooseAsync(sheet, "Execution target", "local-k3s");
        await sheet.GetByLabel("Notes").FillAsync("The shared cluster's first: the landing zone's operators, and one slot.");
        await _portal.ShotAsync("walkthrough-environment-new-version");
        await _portal.ConfirmAsync("Start draft", 2000);

        var version = $"{_environment}?tab=versions&version=1.0.0";

        await _portal.GoAsync($"{version}&dialog=edit-foundation&for=1.0.0");
        await _portal.ChooseAsync(_portal.Sheet, "Environment blueprint version", "cluster-landing-zone");
        await _portal.ShotAsync("walkthrough-environment-foundation");
        await _portal.ConfirmAsync("Save", 2000);

        // A slot named for where it is, which is also its namespace on a cluster target that names none.
        await _portal.GoAsync($"{version}&dialog=edit-slot&for=1.0.0%7Cdefault", 2000);
        sheet = _portal.Sheet;
        await sheet.GetByLabel("Name", new() { Exact = true }).FillAsync(Slot);
        await sheet.GetByRole(AriaRole.Button, new() { Name = "Add entry" }).ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(500);
        await sheet.GetByLabel("Key", new() { Exact = true }).Last.FillAsync("region");
        await _portal.Page.WaitForTimeoutAsync(400);
        var region = sheet.GetByLabel("Value of region");
        await region.ClickAsync();
        await region.FillAsync(Slot);
        await _portal.Page.Keyboard.PressAsync("Tab");
        await _portal.Page.WaitForTimeoutAsync(600);
        await _portal.ShotAsync("walkthrough-environment-slot");
        await _portal.ConfirmAsync("Save", 2000);

        await _portal.GoAsync(version, 2000);
        StringAssert.Contains(await _portal.TextAsync(), "Target | platform/local-k3s");
        await _portal.ShotAsync("walkthrough-environment-draft", fullPage: true);

        await _portal.GoAsync($"{version}&dialog=publish-version&for=1.0.0");
        await _portal.ShotAsync("walkthrough-environment-publish");
        await _portal.Sheet.GetByRole(AriaRole.Button, new() { NameRegex = new Regex("^publish", RegexOptions.IgnoreCase) }).Last.ClickAsync();
        await _portal.SettleAsync(2500);

        // Built when its PostgreSQL cluster is: the last thing the slot level makes.
        // Found before its operator has written a status, so every field is asked for, never assumed.
        await UntilInClusterAsync("The slot's PostgreSQL cluster", async () =>
            await CustomObjectAsync("postgresql.cnpg.io", "v1", "clusters", "postgres") is { } cluster
            && cluster.TryGetProperty("status", out var status)
            && status.TryGetProperty("phase", out var phase)
            && phase.GetString() == "Cluster in healthy state");

        await _portal.UntilAsync(_environment, text => text.Contains("Healthy", StringComparison.Ordinal), "The environment reporting healthy");
        await _portal.ShotAsync("walkthrough-environment");
    }

    // ── The catalogue: a system, the component, its build, its resources ──

    private async Task CatalogAsync()
    {
        await CreateCatalogEntryAsync("/workspace/software-systems", "storefront", "walkthrough-new-system", async sheet =>
            await sheet.GetByLabel("Description").FillAsync("What a shopper uses to buy: the cart, the checkout and what they call."));

        await CreateCatalogEntryAsync("/workspace/components", "cart-service", "walkthrough-new-component", async sheet =>
        {
            await _portal.PickAsync(sheet, "Software system", "storefront", "checkout/storefront");
            await _portal.PickAsync(sheet, "Blueprint", "web-service", "platform/web-service");
            await sheet.GetByLabel("Description").FillAsync("Keeps each shopper's cart: in the cache while they shop, in the database once they check out.");
        });

        foreach (var (name, blueprint, description, shot) in new[]
        {
            ("cart-db", "postgres-database", "The carts checked out, kept for the order that follows.", "walkthrough-new-resource"),
            ("cart-cache", "redis-instance", "Carts while they are being filled.", (string?)null)
        })
        {
            await CreateCatalogEntryAsync("/workspace/resources", name, shot, async sheet =>
            {
                await _portal.PickAsync(sheet, "Software system", "storefront", "checkout/storefront");
                await _portal.PickAsync(sheet, "Blueprint", blueprint, $"platform/{blueprint}");
                await sheet.GetByLabel("Description").FillAsync(description);
            });
        }

        await _portal.GoAsync("/platform/artifacts?dialog=publish");
        var artifact = _portal.Sheet;
        await _portal.PickAsync(artifact, "Component", "cart-service", "checkout/cart-service");
        await artifact.GetByLabel("Repository", new() { Exact = true }).FillAsync("ghcr.io/lembosproj/northwind/apps/cart-service");
        await artifact.GetByLabel("Tag", new() { Exact = true }).FillAsync("1.1.0");
        await artifact.GetByLabel("Digest", new() { Exact = true }).FillAsync(CartServiceDigest);
        await artifact.GetByLabel("Source repository", new() { Exact = true }).FillAsync("https://github.com/lembosproj/northwind");
        await artifact.GetByLabel("Commit", new() { Exact = true }).FillAsync(CartServiceCommit);
        await artifact.GetByLabel("Ref", new() { Exact = true }).FillAsync("apps/v1.1.0");
        await _portal.PickAsync(artifact, "Owner", "Checkout", "Checkout Squad");
        await _portal.ShotAsync("walkthrough-publish-artifact");
        await _portal.ConfirmAsync("Publish");
    }

    private async Task CreateCatalogEntryAsync(string list, string name, string? shot, Func<ILocator, Task> fill)
    {
        await _portal.GoAsync($"{list}?dialog=new");
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Namespace").FillAsync("checkout");
        await sheet.GetByLabel("Name", new() { Exact = true }).FillAsync(name);
        await _portal.PickAsync(sheet, "Owner", "Checkout", "Checkout Squad");
        await fill(sheet);

        if (shot is not null)
            await _portal.ShotAsync(shot);

        await _portal.ConfirmAsync("Create");
    }

    // ── The resources, placed and provisioned ──

    private async Task ResourcesAsync()
    {
        foreach (var (name, notes, prefix) in new[]
        {
            ("cart-db", "The cart database, in the dev environment's one slot.", "walkthrough-cart-db"),
            ("cart-cache", "The cart cache, in the dev environment's one slot.", "walkthrough-cart-cache")
        })
        {
            var resource = await _portal.LinkAsync("/workspace/resources", $"checkout/{name}", "/workspace/resources/");
            await DeclareSpecAsync(resource, prefix);
            await SpecDraftAsync(resource, "1.0.0", notes, prefix);
            await PlaceAsync(resource, prefix);
            await PublishSpecAsync(resource, "1.0.0", prefix);
        }

        // The cluster says it: a database in the cluster the environment named, and a cache running its image.
        await UntilInClusterAsync("The cart database", async () =>
            (await CustomObjectAsync("postgresql.cnpg.io", "v1", "databases", "cart-db")) is { } database
            && database.TryGetProperty("spec", out var spec) && spec.TryGetProperty("cluster", out var cluster)
            && cluster.TryGetProperty("name", out var name) && name.GetString() == "postgres"
            && database.TryGetProperty("status", out var status) && status.TryGetProperty("applied", out var applied) && applied.GetBoolean());

        await UntilInClusterAsync("The cart cache", async () =>
            (await _quickstart.Cluster.CoreV1.ListNamespacedPodAsync(Slot)).Items
            .Any(pod => pod.Metadata.Name == "cart-cache-0" && pod.Status.Phase == "Running"));
    }

    // ── checkout/cart-service ──

    private async Task ComponentAsync()
    {
        var component = await _portal.LinkAsync("/workspace/components", "checkout/cart-service", "/workspace/components/");

        await DependenciesAsync(component, ["checkout/cart-db", "checkout/cart-cache"]);
        await DeclareSpecAsync(component, "walkthrough-cart-service");
        await SpecDraftAsync(component, "1.0.0", "cart-service in the dev environment, wired to its database and cache.", "walkthrough-cart-service");
        await PlaceAsync(component, "walkthrough-cart-service");

        // Each field of each binding read from what the resource published where it stands — never typed in.
        await BindAsync(component,
        [
            new("cartDb", [("endpoint", "checkout/cart-db", "endpoint"), ("url", "checkout/cart-db", "url"), ("secretRef", "checkout/cart-db", "secret_ref")]),
            new("cache", [("endpoint", "checkout/cart-cache", "endpoint"), ("url", "checkout/cart-cache", "url")])
        ]);

        await PublishSpecAsync(component, "1.0.0", "walkthrough-cart-service");
        await ReleaseAsync(component);

        // Running, ready, and given what its bindings read: where the database and the cache are, and the database's
        // credentials from the secret its operator wrote.
        string[] expected = ["CART_DB_ENDPOINT", "CART_DB_URL", "CART_DB_SECRET_REF", "CART_DB_USERNAME", "CART_DB_PASSWORD", "CACHE_ENDPOINT", "CACHE_URL"];

        await UntilInClusterAsync("cart-service ready, with every binding", async () =>
        {
            var deployments = await _quickstart.Cluster.AppsV1.ListNamespacedDeploymentAsync(Slot);
            var deployment = deployments.Items.FirstOrDefault(item => item.Metadata.Name.Contains("cart-service", StringComparison.Ordinal));
            var names = deployment?.Spec.Template.Spec.Containers[0].Env?.Select(variable => variable.Name).ToHashSet() ?? [];

            return deployment?.Status.ReadyReplicas >= 1 && expected.All(names.Contains);
        });

        // And what the service itself says, through the ingress as a caller reaches it: every binding reachable. Its
        // variables being there says what it was given; this says what it was given works.
        await UntilAsync("cart-service reaching its database and its cache", async () =>
        {
            using var http = new HttpClient();
            using var request = new HttpRequestMessage(HttpMethod.Get, "http://localhost/dependencies");
            request.Headers.Host = "checkout-cart-service.dev.local";
            using var response = await http.SendAsync(request);

            if (!response.IsSuccessStatusCode)
                return false;

            var answer = JsonDocument.Parse(await response.Content.ReadAsStringAsync()).RootElement;
            TestContext.WriteLine($"   /dependencies: {answer}");
            return answer.TryGetProperty("reachable", out var reachable) && reachable.GetBoolean();
        });

        await _portal.GoAsync($"{component}?tab=releases", 2000);
        await _portal.ShotAsync("walkthrough-cart-service-released");
    }

    private async Task UntilAsync(string what, Func<Task<bool>> done, int attempts = 30)
    {
        for (var attempt = 0; attempt < attempts; attempt++)
        {
            try
            {
                if (await done())
                    return;
            }
            catch (HttpRequestException)
            {
                // Not routed yet.
            }

            await Task.Delay(TimeSpan.FromSeconds(10));
        }

        Assert.Fail($"{what} never happened.");
    }

    private async Task DependenciesAsync(string component, string[] resources)
    {
        await _portal.GoAsync($"{component}?tab=dependencies&dialog=dependencies");
        var sheet = _portal.Sheet;

        for (var index = 0; index < resources.Length; index++)
        {
            await sheet.GetByRole(AriaRole.Button, new() { Name = "Add dependency" }).ClickAsync();
            await _portal.Page.WaitForTimeoutAsync(600);

            var row = sheet.Locator(".dependency-row").Nth(index);
            await _portal.ChooseAsync(row, "Relation", "Needs this to run");
            await _portal.ChooseAsync(row, "Type", "Resource");
            await _portal.PickAsync(row, "Target", resources[index].Split('/')[1], resources[index]);
        }

        await _portal.ShotAsync("walkthrough-component-dependencies");
        await _portal.ConfirmAsync("Save");
    }

    private async Task BindAsync(string component, Binding[] bindings)
    {
        await _portal.GoAsync($"{component}?tab=version&dialog=spec-input&for=common%7CresourceBindings", 2000);
        var sheet = _portal.Sheet;

        for (var index = 0; index < bindings.Length; index++)
        {
            var (key, fields) = bindings[index];
            await sheet.GetByRole(AriaRole.Button, new() { Name = "Add entry" }).ClickAsync();
            await _portal.Page.WaitForTimeoutAsync(600);

            var entry = sheet.Locator(".map-entry-fields").Nth(index);
            await entry.GetByLabel("Key", new() { Exact = true }).FillAsync(key);
            await _portal.Page.Keyboard.PressAsync("Tab");
            await _portal.Page.WaitForTimeoutAsync(500);

            foreach (var (field, resource, output) in fields)
            {
                await _portal.ChooseByNameAsync(entry, $"How {field} is answered", "Dependency");
                await _portal.ChooseByNameAsync(entry, $"Dependency {field} reads", resource);
                await _portal.ChooseByNameAsync(entry, $"Output {field} reads", output);
            }
        }

        await _portal.ShotAsync("walkthrough-cart-service-bindings");
        await _portal.ConfirmAsync("Save", 2000);
    }

    private async Task ReleaseAsync(string component)
    {
        await _portal.GoAsync($"{component}?tab=releases", 2000);
        await _portal.Page.GetByRole(AriaRole.Button, new() { NameRegex = new Regex("new release", RegexOptions.IgnoreCase) }).First.ClickAsync();
        await _portal.SettleAsync(1500);

        var panel = _portal.Page.Locator(".new-release");
        await panel.GetByLabel("Description").FillAsync("cart-service's first release: build 1.1.0, wired to its database and cache.");
        await _portal.Page.WaitForTimeoutAsync(400);
        await _portal.ShotAsync("walkthrough-cart-service-new-release");
        await panel.GetByRole(AriaRole.Button, new() { Name = "Create and deploy" }).ClickAsync();
        await _portal.SettleAsync(3000);
    }

    // ── A spec: declared, drafted, placed, published ──

    private async Task DeclareSpecAsync(string subject, string prefix)
    {
        await _portal.GoAsync($"{subject}?tab=version&dialog=declare-spec");
        var sheet = _portal.Sheet;

        if (!(await sheet.GetByLabel("Owned by", new() { Exact = true }).InputValueAsync()).Contains("Checkout", StringComparison.Ordinal))
            await _portal.PickAsync(sheet, "Owned by", "Checkout", "Checkout Squad");

        await _portal.ShotAsync($"{prefix}-declare-spec");
        await _portal.ConfirmAsync("Declare");
    }

    private async Task SpecDraftAsync(string subject, string tag, string notes, string prefix)
    {
        await _portal.GoAsync($"{subject}?tab=version&dialog=new-version");
        await _portal.Sheet.GetByLabel("Version tag").FillAsync(tag);
        await _portal.Sheet.GetByLabel("Notes").FillAsync(notes);
        await _portal.ShotAsync($"{prefix}-new-spec-version");
        await _portal.ConfirmAsync("Start draft", 2500);
    }

    /// <summary>Where the draft runs: the environment, and the slot of it, one instance.</summary>
    private async Task PlaceAsync(string subject, string prefix)
    {
        await _portal.GoAsync($"{subject}?tab=version&dialog=spec-placement&for=new", 2000);
        var sheet = _portal.Sheet;
        await _portal.ChooseAsync(sheet, "Environment", EnvironmentName);
        await _portal.Page.WaitForTimeoutAsync(800);

        var slot = sheet.Locator(".mud-checkbox", new() { HasText = Slot }).First.Locator("input");

        if (!await slot.IsCheckedAsync())
            await slot.CheckAsync(new() { Force = true });

        await _portal.Page.WaitForTimeoutAsync(500);
        await _portal.ShotAsync($"{prefix}-placement");
        await _portal.ConfirmAsync("Add");
    }

    private async Task PublishSpecAsync(string subject, string tag, string prefix)
    {
        await _portal.GoAsync($"{subject}?tab=version", 2000);
        await _portal.Page.Locator("[role=tabpanel] a, [role=tabpanel] button", new() { HasText = tag })
            .Filter(new() { HasNotText = "New version" }).First.ClickAsync();
        await _portal.SettleAsync(1500);
        await _portal.ShotAsync($"{prefix}-spec-draft", fullPage: true);

        await _portal.GoAsync($"{_portal.Page.Url[Quickstart.Portal.Length..]}&dialog=publish-version&for={tag}");
        await _portal.ShotAsync($"{prefix}-spec-publish");
        await _portal.Sheet.GetByRole(AriaRole.Button, new() { NameRegex = new Regex("^publish", RegexOptions.IgnoreCase) }).Last.ClickAsync();
        await _portal.SettleAsync(2500);

        Assert.AreEqual(0, await _portal.Sheet.CountAsync(), $"Publishing {tag} left its sheet open.");
    }

    // ── The cluster ──

    private async Task<JsonElement?> CustomObjectAsync(string group, string version, string plural, string name)
    {
        try
        {
            var found = await _quickstart.Cluster.CustomObjects.GetNamespacedCustomObjectAsync<JsonElement>(group, version, Slot, plural, name);
            return found;
        }
        catch (k8s.Autorest.HttpOperationException ex) when (ex.Response.StatusCode == System.Net.HttpStatusCode.NotFound)
        {
            return null;
        }
    }

    private async Task UntilInClusterAsync(string what, Func<Task<bool>> done, int attempts = 60)
    {
        for (var attempt = 0; attempt < attempts; attempt++)
        {
            try
            {
                if (await done())
                {
                    TestContext.WriteLine($"   {what}: in the cluster.");
                    return;
                }
            }
            catch (k8s.Autorest.HttpOperationException)
            {
                // Not there yet: the namespace or the resource type does not exist.
            }

            await Task.Delay(TimeSpan.FromSeconds(10));
        }

        Assert.Fail($"{what} never appeared in the cluster.");
    }
}
