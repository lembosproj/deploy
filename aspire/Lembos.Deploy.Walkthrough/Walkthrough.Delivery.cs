using System.Text.Json;
using System.Text.RegularExpressions;
using k8s;
using Microsoft.Playwright;

namespace Lembos.Deploy.Walkthrough;

public sealed partial class Walkthrough
{
    /// <summary>The sample's sandbox, as the Northwind seed builds it, with its one slot under the name it starts with.</summary>
    private const string EnvironmentName = "northwind/sandbox";
    private const string Slot = "default";
    private const string Region = "eu-west-1";

    /// <summary>The EKS cluster the landing zone builds, named after the environment, and the slot's namespace in it.</summary>
    private const string EnvironmentCluster = "northwind-sandbox";
    private const string SlotNamespace = "sandbox-default";

    /// <summary>
    /// Northwind's cart-service build 1.0.0 — its image's digest and the commit it was built from, as the apps release
    /// published them. A build is recorded by the pipeline that made it; the walkthrough stands in for that pipeline.
    /// </summary>
    private const string CartServiceTag = "1.0.0";
    private const string CartServiceDigest = "sha256:d3ea9f077f81517230888d59170543cffb3d27db75012be66f4d84059c007fe7";
    private const string CartServiceCommit = "97d9e98f46bfd6b9bfaf059856dc6273293259fc";

    private string _environment = null!;

    /// <summary>A binding's field, read from one of a resource's outputs.</summary>
    private sealed record Binding(string Key, (string Field, string Resource, string Output)[] Fields);

    // ── northwind/sandbox ──

    private async Task EnvironmentAsync()
    {
        await _portal.GoAsync("/platform/environments?dialog=new");
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Namespace").FillAsync("northwind");
        await sheet.GetByLabel("Name", new LocatorGetByLabelOptions { Exact = true }).FillAsync("sandbox");
        await _portal.ChooseAsync(sheet, "Stage", "Development");
        await _portal.ChooseAsync(sheet, "Type", "Shared");
        await _portal.PickAsync(sheet, "Owner", string.Empty, "Platform");
        await sheet.GetByLabel("Description").FillAsync("Where anything may be tried, and anything may be broken.");
        await _portal.ShotAsync("walkthrough-new-environment");

        // Creating lands on the environment with its first version's sheet open, so this one is not "confirmed".
        await sheet.GetByRole(AriaRole.Button, new LocatorGetByRoleOptions { Name = "Create", Exact = true }).ClickAsync();
        await _portal.Page.WaitForURLAsync(new Regex("/platform/environments/[0-9a-f-]{36}"));
        await _portal.SettleAsync(2000);
        _environment = new Uri(_portal.Page.Url).AbsolutePath;

        await _portal.GoAsync($"{_environment}?tab=versions&dialog=new-version");
        sheet = _portal.Sheet;
        await sheet.GetByLabel("Version tag").FillAsync("1.0.0");
        await _portal.ChooseAsync(sheet, "Built from", "aws/landing-zone");
        await _portal.ChooseAsync(sheet, "Execution target", "aws-nonproduction");
        await sheet.GetByLabel("Notes").FillAsync("The sandbox's first: its own network and cluster, and one slot.");
        await _portal.ShotAsync("walkthrough-environment-new-version");
        await _portal.ConfirmAsync("Start draft", 2000);

        var version = $"{_environment}?tab=versions&version=1.0.0";

        // The region the account's entry pins, as the seed's: every provider block in the environment is given it, and
        // the state the platform keeps for what runs there is in it. Empty, each slot's region dimension says, and this
        // slot names none.
        await _portal.GoAsync($"{version}&dialog=edit-target&for=1.0.0%7Caws", 2000);
        sheet = _portal.Sheet;
        await sheet.GetByLabel("Region", new LocatorGetByLabelOptions { Exact = true }).FillAsync(Region);
        await _portal.Page.Keyboard.PressAsync("Tab");
        await _portal.ShotAsync("walkthrough-environment-region");
        await _portal.ConfirmAsync("Save", 2000);

        // What the landing zone leaves to each environment: a network of its own, published by Auto Mode's load
        // balancers under the environment's own domain.
        await EnvironmentInputAsync(version, "load_balancing", "auto_mode", shot: "walkthrough-environment-input");
        await EnvironmentInputAsync(version, "cidr_block", "10.10.0.0/16");
        await EnvironmentInputAsync(version, "availability_zones", "2");
        await EnvironmentInputAsync(version, "kubernetes_version", "1.31");
        await EnvironmentInputAsync(version, "ingress_domain", "sandbox.northwind.dev.localhost");
        await EnvironmentInputAsync(version, "tags", map: [("environment", "sandbox"), ("managed-by", "lembos")]);

        // And what it promised whatever runs here.
        await EnvironmentOutputAsync(version, "tier", "small");
        await EnvironmentOutputAsync(version, "ingressClass", "alb");
        await EnvironmentOutputAsync(version, "ingressPortSuffix", ":4480");

        // Its one slot: the market it serves, and how much of the cluster it may use. The quota leaves room for one pod
        // more than is placed there, which a rolling update needs.
        await _portal.GoAsync($"{version}&dialog=edit-slot&for=1.0.0%7C{Slot}", 2000);
        sheet = _portal.Sheet;
        await _portal.FillMapAsync(sheet, [("country", "nl")]);
        await _portal.ShotAsync("walkthrough-environment-slot");
        await _portal.ConfirmAsync("Save", 2000);

        await _portal.GoAsync($"{version}&dialog=edit-slot-input&for=1.0.0%2F{Slot}%7Cquota", 2000);
        sheet = _portal.Sheet;
        await _portal.AnswerEachAsync(sheet,
        [
            ("requests_cpu", "6"), ("requests_memory", "80Gi"), ("limits_cpu", "6"), ("limits_memory", "160Gi"), ("pods", "40")
        ], addEntries: false);

        await _portal.ShotAsync("walkthrough-environment-slot-quota");
        await _portal.ConfirmAsync("Save", 2000);

        await _portal.GoAsync(version, 2000);
        await _portal.ShotAsync("walkthrough-environment-draft", fullPage: true);

        await _portal.GoAsync($"{version}&dialog=publish-version&for=1.0.0");
        await _portal.ShotAsync("walkthrough-environment-publish");
        await _portal.Sheet.GetByRole(AriaRole.Button, new LocatorGetByRoleOptions { NameRegex = new Regex("^publish", RegexOptions.IgnoreCase) }).Last.ClickAsync();
        await _portal.SettleAsync(2500);

        // Its network and cluster are built while the resource and component blueprints are written; ResourcesAsync
        // waits for them.
    }

    /// <summary>
    /// An input the landing zone left to the environment, answered with a value: chosen where its schema lists the
    /// values it takes, typed where it does not, as a Terraform variable's validation lists none.
    /// </summary>
    private async Task EnvironmentInputAsync(
        string version, string input, string? value = null, string? shot = null, (string Key, string Value)[]? map = null)
    {
        await _portal.GoAsync($"{version}&dialog=edit-input&for=1.0.0%7C{input}", 1500);
        var sheet = _portal.Sheet;
        // A map is answered an entry at a time, so only a single value is chosen as one first.
        if (map is null)
        {
            await _portal.ChooseByNameAsync(sheet, $"How {input} is answered", "Value");
            await _portal.Page.WaitForTimeoutAsync(500);
        }

        if (map is not null)
        {
            await _portal.AnswerEachAsync(sheet, map, addEntries: true);
        }
        else if (await sheet.Locator($"div.mud-select:has([aria-label=\"{input}\"])").CountAsync() > 0)
        {
            await _portal.ChooseByNameAsync(sheet, input, value!);
        }
        else
        {
            var field = sheet.GetByLabel(input, new LocatorGetByLabelOptions { Exact = true });
            await field.FillAsync(value!);
            await _portal.Page.Keyboard.PressAsync("Tab");
        }

        await _portal.Page.WaitForTimeoutAsync(400);

        if (shot is not null)
            await _portal.ShotAsync(shot);

        await _portal.ConfirmAsync("Save", 1500);
    }

    /// <summary>A value the landing zone promised and left to the environment to say.</summary>
    private async Task EnvironmentOutputAsync(string version, string output, string value)
    {
        await _portal.GoAsync($"{version}&dialog=edit-output&for=1.0.0%7C{output}", 1500);
        var field = _portal.Sheet.GetByLabel(output, new LocatorGetByLabelOptions { Exact = true });
        await field.FillAsync(value);
        await _portal.Page.Keyboard.PressAsync("Tab");
        await _portal.Page.WaitForTimeoutAsync(400);
        await _portal.ConfirmAsync("Save", 1500);
    }

    // ── The catalogue: a system, the component, its build, its resources ──

    private async Task CatalogAsync()
    {
        await CreateCatalogEntryAsync("/workspace/software-systems", "checkout-experience", "walkthrough-new-system", async sheet =>
            await sheet.GetByLabel("Description").FillAsync("The basket, the funnel, and the front end a customer actually sees."));

        await CreateCatalogEntryAsync("/workspace/resources", "checkout-session-cache", "walkthrough-new-resource", async sheet =>
        {
            await _portal.PickAsync(sheet, "Software system", "checkout-experience", "checkout/checkout-experience");
            await _portal.PickAsync(sheet, "Blueprint", "redis", "aws/redis");
            await sheet.GetByLabel("Description").FillAsync("In-flight baskets and funnel state. Loss is survivable; latency is not.");
        });

        await CreateCatalogEntryAsync("/workspace/components", "cart-service", "walkthrough-new-component", async sheet =>
        {
            await _portal.PickAsync(sheet, "Software system", "checkout-experience", "checkout/checkout-experience");
            await _portal.PickAsync(sheet, "Blueprint", "service", "kubernetes/service");
            await sheet.GetByLabel("Description").FillAsync("Holds baskets between visits.");
        });

        await _portal.GoAsync("/platform/artifacts?dialog=publish");
        var artifact = _portal.Sheet;
        await _portal.PickAsync(artifact, "Component", "cart-service", "checkout/cart-service");
        await artifact.GetByLabel("Repository", new LocatorGetByLabelOptions { Exact = true }).FillAsync("ghcr.io/lembosproj/northwind/apps/cart-service");
        await artifact.GetByLabel("Tag", new LocatorGetByLabelOptions { Exact = true }).FillAsync(CartServiceTag);
        await artifact.GetByLabel("Digest", new LocatorGetByLabelOptions { Exact = true }).FillAsync(CartServiceDigest);
        await artifact.GetByLabel("Source repository", new LocatorGetByLabelOptions { Exact = true }).FillAsync("https://github.com/lembosproj/northwind");
        await artifact.GetByLabel("Commit", new LocatorGetByLabelOptions { Exact = true }).FillAsync(CartServiceCommit);
        await artifact.GetByLabel("Ref", new LocatorGetByLabelOptions { Exact = true }).FillAsync("apps/v1.0.0");
        await _portal.PickAsync(artifact, "Owner", "Checkout", "Checkout Squad");
        await _portal.ShotAsync("walkthrough-publish-artifact");
        await _portal.ConfirmAsync("Publish");
    }

    private async Task CreateCatalogEntryAsync(string list, string name, string? shot, Func<ILocator, Task> fill)
    {
        await _portal.GoAsync($"{list}?dialog=new");
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Namespace").FillAsync("checkout");
        await sheet.GetByLabel("Name", new LocatorGetByLabelOptions { Exact = true }).FillAsync(name);
        await _portal.PickAsync(sheet, "Owner", "Checkout", "Checkout Squad");
        await fill(sheet);

        if (shot is not null)
            await _portal.ShotAsync(shot);

        await _portal.ConfirmAsync("Create");
    }

    // ── The resources, placed and provisioned ──

    private async Task ResourcesAsync()
    {
        // The environment first: its network, its cluster and its slot's namespace, built while the blueprints were
        // written.
        await _portal.UntilAsync(_environment, text => text.Contains("Healthy", StringComparison.Ordinal),
            "The environment reporting healthy", attempts: 90);
        await _portal.ShotAsync("walkthrough-environment");

        var cache = await _portal.LinkAsync("/workspace/resources", Cache, "/workspace/resources/");
        await DeclareSpecAsync(cache, "walkthrough-session-cache");
        await SpecDraftAsync(cache, "1.0.0", $"Where {Cache} stands: beside the cart, in every slot it runs in.", "walkthrough-session-cache");
        await PlaceAsync(cache, "walkthrough-session-cache");
        await PublishSpecAsync(cache, "1.0.0", "walkthrough-session-cache");

        // Built in the account, saying where it is: an ElastiCache replication group in the environment's network.
        await _portal.UntilAsync($"{cache}?tab=activity", text => text.Contains("Deployed", StringComparison.Ordinal),
            $"{Cache} deployed", attempts: 90);
        await _portal.ShotAsync("walkthrough-session-cache-deployed");
    }

    private const string Cache = "checkout/checkout-session-cache";


    // ── checkout/cart-service ──

    private async Task ComponentAsync()
    {
        var component = await _portal.LinkAsync("/workspace/components", "checkout/cart-service", "/workspace/components/");

        await DependenciesAsync(component, [Cache]);
        await DeclareSpecAsync(component, "walkthrough-cart-service");
        await SpecDraftAsync(component, "1.0.0", "What checkout/cart-service needs to run, and what it depends on — in the sandbox.", "walkthrough-cart-service");
        await PlaceAsync(component, "walkthrough-cart-service");

        // What the team says: two replicas, and its settings.
        await SpecValueAsync(component, "replicas", "2");
        await SpecValueAsync(component, "config", map: [("LOG_LEVEL", "info"), ("CART_TTL_MINUTES", "30")], shot: "walkthrough-cart-service-config");

        // Each field of the binding read from what the cache published where it stands — never typed in. The handle is
        // the dependency's name, camel-cased.
        await BindAsync(component,
        [
            new Binding("checkoutSessionCache", [("endpoint", Cache, "endpoint"), ("port", Cache, "port"), ("secretRef", Cache, "secret_ref")])
        ]);

        await PublishSpecAsync(component, "1.0.0", "walkthrough-cart-service");
        await ReleaseAsync(component);

        // Running, ready, and given what its spec says: where the cache is, where its credential is kept, and its
        // settings. Checked in the cluster the environment built, in the slot's namespace.
        string[] expected =
        [
            "CHECKOUT_SESSION_CACHE_ENDPOINT", "CHECKOUT_SESSION_CACHE_PORT", "CHECKOUT_SESSION_CACHE_SECRET_REF",
            "LOG_LEVEL", "CART_TTL_MINUTES"
        ];

        await UntilInClusterAsync("cart-service ready, with every binding", async () =>
        {
            var cluster = Quickstart.ClusterOf(EnvironmentCluster)
                          ?? throw new k8s.Autorest.HttpOperationException($"No cluster {EnvironmentCluster} yet.");
            var deployments = await cluster.AppsV1.ListNamespacedDeploymentAsync(SlotNamespace);
            var deployment = deployments.Items.FirstOrDefault(item => item.Metadata.Name.Contains("cart-service", StringComparison.Ordinal));
            var names = deployment?.Spec.Template.Spec.Containers[0].Env?.Select(variable => variable.Name).ToHashSet() ?? [];

            if (deployment is not null)
                Progress($"   cart-service: {deployment.Status.ReadyReplicas ?? 0} ready, given {string.Join(", ", names.Where(expected.Contains))}");

            return deployment?.Status.ReadyReplicas >= 1 && expected.All(names.Contains);
        });

        // Its own address, http://cart-service-default.sandbox.northwind.dev.localhost:4480, through the load balancer Floci
        // made for its Ingress. /dependencies says whether it reaches what it is bound to: the cache. Dialled at 127.0.0.1
        // with the name as the Host header, since not every resolver gives a *.localhost name the loopback address.
        await UntilAsync("cart-service answers at its address and reaches the cache", async () =>
        {
            using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(10) };
            using var request = new HttpRequestMessage(HttpMethod.Get, "http://127.0.0.1:4480/dependencies");
            request.Headers.Host = "cart-service-default.sandbox.northwind.dev.localhost";
            using var response = await http.SendAsync(request);
            var body = await response.Content.ReadAsStringAsync();

            Progress($"   cart-service at its address: {(int)response.StatusCode} {body[..Math.Min(body.Length, 300)]}");

            if (!response.IsSuccessStatusCode)
                return false;

            using var answer = JsonDocument.Parse(body);
            return answer.RootElement.TryGetProperty("reachable", out var reachable) && reachable.GetBoolean();
        });

        await _portal.GoAsync($"{component}?tab=activity", 2000);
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
            catch (Exception exception) when (exception is HttpRequestException or TaskCanceledException or JsonException)
            {
                // Not routed yet, or the load balancer answered before the pod did.
            }

            await Task.Delay(TimeSpan.FromSeconds(10));
        }

        Assert.Fail($"{what} never happened.");
    }

    /// <summary>What the component needs to run, added one at a time, as the Dependencies tab does.</summary>
    private async Task DependenciesAsync(string component, string[] resources)
    {
        foreach (var resource in resources)
        {
            await _portal.GoAsync($"{component}?tab=dependencies&dialog=add-dependency");
            var sheet = _portal.Sheet;
            await _portal.ChooseAsync(sheet, "Relation", "Needs this to run");
            await _portal.ChooseAsync(sheet, "Type", "Resource");
            await _portal.PickAsync(sheet, "Target", resource.Split('/')[1], resource);
            await _portal.ConfirmAsync("Add");
        }

        await _portal.GoAsync($"{component}?tab=dependencies", 2000);
        await _portal.ShotAsync("walkthrough-component-dependencies");
    }

    /// <summary>One of the spec's inputs, answered with a value: typed, or a map's entries.</summary>
    private async Task SpecValueAsync(
        string component, string input, string? value = null, (string Key, string Value)[]? map = null, string? shot = null)
    {
        await _portal.GoAsync($"{component}?tab=versions&dialog=spec-input&for=common%7C{input}", 2000);
        var sheet = _portal.Sheet;
        if (map is not null)
        {
            await _portal.AnswerEachAsync(sheet, map, addEntries: true);
        }
        else
        {
            await _portal.ChooseByNameAsync(sheet, $"How {input} is answered", "Value");
            await _portal.Page.WaitForTimeoutAsync(500);
            await sheet.GetByLabel(input, new LocatorGetByLabelOptions { Exact = true }).Last.FillAsync(value!);
            await _portal.Page.Keyboard.PressAsync("Tab");
            await _portal.Page.WaitForTimeoutAsync(400);
        }

        if (shot is not null)
            await _portal.ShotAsync(shot);

        await _portal.ConfirmAsync("Save", 2000);
    }

    private async Task BindAsync(string component, Binding[] bindings)
    {
        await _portal.GoAsync($"{component}?tab=versions&dialog=spec-input&for=common%7CresourceBindings", 2000);
        var sheet = _portal.Sheet;

        for (var index = 0; index < bindings.Length; index++)
        {
            var (key, fields) = bindings[index];
            await sheet.GetByRole(AriaRole.Button, new LocatorGetByRoleOptions { Name = "Add entry" }).ClickAsync();
            await _portal.Page.WaitForTimeoutAsync(600);

            var entry = sheet.Locator(".map-entry-fields").Nth(index);
            await entry.GetByLabel("Key", new LocatorGetByLabelOptions { Exact = true }).FillAsync(key);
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
        await _portal.GoAsync($"{component}?tab=activity&dialog=new-release", 2500);

        var panel = _portal.Page.Locator(".new-release");
        await panel.GetByLabel("Description").FillAsync("cart-service's first release: build 1.0.0, wired to the session cache.");
        await _portal.Page.WaitForTimeoutAsync(400);
        await _portal.ShotAsync("walkthrough-cart-service-new-release");
        await panel.GetByRole(AriaRole.Button, new LocatorGetByRoleOptions { Name = "Create and deploy" }).ClickAsync();
        await _portal.SettleAsync(3000);
    }

    // ── A spec: declared, drafted, placed, published ──

    private async Task DeclareSpecAsync(string subject, string prefix)
    {
        await _portal.GoAsync($"{subject}?tab=versions&dialog=declare-spec");
        var sheet = _portal.Sheet;

        if (!(await sheet.GetByLabel("Owned by", new LocatorGetByLabelOptions { Exact = true }).InputValueAsync()).Contains("Checkout", StringComparison.Ordinal))
            await _portal.PickAsync(sheet, "Owned by", "Checkout", "Checkout Squad");

        await _portal.ShotAsync($"{prefix}-declare-spec");
        await _portal.ConfirmAsync("Declare");
    }

    private async Task SpecDraftAsync(string subject, string tag, string notes, string prefix)
    {
        await _portal.GoAsync($"{subject}?tab=versions&dialog=new-version");
        await _portal.Sheet.GetByLabel("Version tag").FillAsync(tag);
        await _portal.Sheet.GetByLabel("Notes").FillAsync(notes);
        await _portal.ShotAsync($"{prefix}-new-spec-version");
        await _portal.ConfirmAsync("Start draft", 2500);
    }

    /// <summary>Where the draft runs: the environment, and the slot of it, one instance.</summary>
    private async Task PlaceAsync(string subject, string prefix)
    {
        await _portal.GoAsync($"{subject}?tab=versions&dialog=spec-placement&for=new", 2000);
        var sheet = _portal.Sheet;
        await _portal.ChooseAsync(sheet, "Environment", EnvironmentName);
        await _portal.Page.WaitForTimeoutAsync(800);

        var slot = sheet.Locator(".mud-checkbox", new LocatorLocatorOptions { HasText = Slot }).First.Locator("input");

        if (!await slot.IsCheckedAsync())
            await slot.CheckAsync(new LocatorCheckOptions { Force = true });

        await _portal.Page.WaitForTimeoutAsync(500);
        await _portal.ShotAsync($"{prefix}-placement");
        await _portal.ConfirmAsync("Add");
    }

    private async Task PublishSpecAsync(string subject, string tag, string prefix)
    {
        await _portal.GoAsync($"{subject}?tab=versions", 2000);
        await _portal.Page.Locator("[role=tabpanel] a, [role=tabpanel] button", new PageLocatorOptions { HasText = tag })
            .Filter(new LocatorFilterOptions { HasNotText = "New version" }).First.ClickAsync();
        await _portal.SettleAsync(1500);
        await _portal.ShotAsync($"{prefix}-spec-draft", fullPage: true);

        await _portal.GoAsync($"{_portal.Page.Url[Quickstart.Portal.Length..]}&dialog=publish-version&for={tag}");
        await _portal.ShotAsync($"{prefix}-spec-publish");
        await _portal.Sheet.GetByRole(AriaRole.Button, new LocatorGetByRoleOptions { NameRegex = new Regex("^publish", RegexOptions.IgnoreCase) }).Last.ClickAsync();
        await _portal.SettleAsync(2500);

        Assert.AreEqual(0, await _portal.Sheet.CountAsync(), $"Publishing {tag} left its sheet open.");
    }

    // ── The cluster ──

    private async Task UntilInClusterAsync(string what, Func<Task<bool>> done, int attempts = 60)
    {
        for (var attempt = 0; attempt < attempts; attempt++)
        {
            try
            {
                if (await done())
                {
                    Progress($"   {what}: in the cluster.");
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
