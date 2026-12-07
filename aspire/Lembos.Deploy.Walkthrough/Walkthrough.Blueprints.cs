using System.Text.RegularExpressions;
using Microsoft.Playwright;

namespace Lembos.Deploy.Walkthrough;

public sealed partial class Walkthrough
{
    // The tools pinned as the sample pins them, so the recipes apply the same way a year from now.
    private const string TerraformVersion = "1.9.5";
    private const string OpenTofuVersion = "1.13.9";
    private const string HelmVersion = "3.16.2";

    private const string Modules = "lembosproj/northwind/modules";
    private const string Charts = "lembosproj/northwind/charts";

    private const string LandingZoneVersion = "1.1.1";

    private string _landingZone = null!;

    /// <summary>
    /// One place of an input: who provides it, and what the blueprint answers there — a reference, a template, a fixed
    /// value or a derivation.
    /// </summary>
    private sealed record Member(
        string Name, string Provider, string? Shape = null, string? Text = null, string? Derived = null,
        (string Key, string Value)[]? Map = null);

    /// <summary>How an input is wired: member by member, or whole.</summary>
    private sealed record Wiring(string Input, Member[] Members, bool Whole = false, string? Shot = null);

    /// <summary>An output a chart's blueprint maps, and where it is read from.</summary>
    private sealed record Output(string Name, string Publisher, string Text, string Description, string? Shot = null);

    /// <summary>A value the landing zone promises and leaves to each environment to say.</summary>
    private sealed record Declared(string Name, string Description);

    // ── aws/landing-zone ──

    private async Task LandingZoneAsync()
    {
        _landingZone = await CreateBlueprintAsync("aws", "landing-zone", "Environment", "Terraform",
            "An environment on AWS: VPC, subnets, IAM, EKS, load balancer and DNS, with a namespace per slot.",
            "walkthrough-new-landing-zone");

        const string version = LandingZoneVersion;
        const string prefix = "walkthrough-landing-zone";

        await DraftAsync(_landingZone, version, $"Northwind's aws/landing-zone module {version}, with aws/namespace 1.0.0 at each slot.");
        await SourceAsync(_landingZone, version, $"{Modules}/aws/landing-zone", version, prefix);
        await ToolAsync(_landingZone, version, TerraformVersion);
        await SlotLevelAsync(_landingZone, version, "Terraform", TerraformVersion, $"{Modules}/aws/namespace", "1.0.0", prefix);
        await ImportAsync(_landingZone, version, 0, "Inputs", null);
        await ImportAsync(_landingZone, version, 1, "Slot inputs", null);

        // The market a slot serves, which every slot must name: what a workload placed there reads to behave locally.
        await DimensionAsync(_landingZone, version, "country", "The market the slot serves, read by what is deployed into it.",
            $"{prefix}-dimension");

        // The platform's own answers; the rest each environment says.
        await WireAsync(_landingZone, version,
        [
            new Wiring("name", [new Member("name", "Blueprint", "Reference", "environment.qualifiedName")]),
            new Wiring("stage", [new Member("stage", "Blueprint", "Reference", "environment.stage")]),
            new Wiring("irsa_enabled", [new Member("irsa_enabled", "Blueprint", "Reference", "target.supportsWorkloadIdentity")]),
            new Wiring("cidr_block", [new Member("cidr_block", "Environment")]),
            new Wiring("availability_zones", [new Member("availability_zones", "Environment")]),
            new Wiring("kubernetes_version", [new Member("kubernetes_version", "Environment")]),
            new Wiring("load_balancing", [new Member("load_balancing", "Environment")], Shot: $"{prefix}-input-load-balancing"),
            new Wiring("ingress_domain", [new Member("ingress_domain", "Environment")]),
            new Wiring("tags", [new Member("tags", "Environment")], Whole: true)
        ]);

        // Each slot's namespace, in the cluster the environment level built: read from its outputs, never typed.
        await WireAsync(_landingZone, version,
        [
            new Wiring("cluster_name", [new Member("cluster_name", "Blueprint", "Reference", "environment.outputs.cluster_name")]),
            new Wiring("cluster_endpoint", [new Member("cluster_endpoint", "Blueprint", "Reference", "environment.outputs.cluster_endpoint")]),
            new Wiring("cluster_ca", [new Member("cluster_ca", "Blueprint", "Reference", "environment.outputs.cluster_ca")]),
            new Wiring("stage", [new Member("stage", "Blueprint", "Reference", "environment.stage")]),
            new Wiring("name", [new Member("name", "Blueprint", "Template", "{{ environment.name }}-{{ environment.slot.name }}")],
                Shot: $"{prefix}-slot-input-name"),
            new Wiring("labels", [new Member("labels", "Blueprint", "Derived", Derived: "slotDimensions")], Whole: true),
            new Wiring("quota", [new Member("quota", "Environment")], Whole: true),
            new Wiring("allowed_namespaces", [new Member("allowed_namespaces", "Environment")])
        ], slot: true);

        // What it promises whatever runs on it, which each environment says: how big what runs there is, and how a
        // service there is published.
        await DeclareOutputsAsync(_landingZone, version,
        [
            new Declared("tier", "The size class workloads here run at."),
            new Declared("ingressClass", "The class the load balancer controller answers to."),
            new Declared("ingressPortSuffix", "Appended to a component's host in its address: ':4480', or empty on port 80.")
        ], $"{prefix}-declared-output");

        // Each slot's namespace becomes a target of its own, in the cluster the environment built.
        await GenerateTargetAsync(_landingZone, version,
        [
            ("serverUrl", "environment.outputs.cluster_endpoint"),
            ("certificateAuthority", "environment.outputs.cluster_ca"),
            ("clusterName", "environment.outputs.cluster_name"),
            ("region", "environment.outputs.region"),
            ("namespace", "outputs.namespace")
        ], $"{prefix}-generated-target");

        await PublishBlueprintAsync(_landingZone, version, prefix);
    }

    // ── aws/redis ──

    private async Task ResourceBlueprintsAsync()
    {
        var redis = await CreateBlueprintAsync("aws", "redis", "Resource", "OpenTofu",
            "A managed Redis instance, sized from a t-shirt class.", "walkthrough-new-redis");

        // OpenTofu, its state kept in the account's own state bucket: the platform keeps either, and a team chooses.
        await ResourceBlueprintAsync(redis, "aws/redis", "OpenTofu", OpenTofuVersion, "S3", "walkthrough-redis",
        [
            new Wiring("engine_version", [new Member("engine_version", "Blueprint", "Fixed value", "7.1")])
        ]);
    }

    /// <summary>
    /// A resource blueprint that runs only on the landing zone: naming it is what lets it read what the landing zone
    /// publishes, and what keeps it from an environment that has no network for it (ADR014).
    /// </summary>
    private async Task ResourceBlueprintAsync(
        string blueprint, string module, string tool, string toolVersion, string? state, string prefix, Wiring[] own)
    {
        const string version = "1.0.0";

        await DraftAsync(blueprint, version, $"Northwind's {module} module {version}.");
        await SourceAsync(blueprint, version, $"{Modules}/{module}", version, prefix);
        await ToolAsync(blueprint, version, toolVersion, state);
        await RunsOnAsync(blueprint, version, "aws/landing-zone", prefix);
        await ImportAsync(blueprint, version, 0, "Inputs", null);

        // Who and where it is, from the platform; how big, from the environment unless the spec says otherwise.
        await WireAsync(blueprint, version,
        [
            new Wiring("name", [new Member("name", "Blueprint", "Reference", "resource.qualifiedName")]),
            new Wiring("environment", [new Member("environment", "Blueprint", "Reference", "environment.qualifiedName")]),
            new Wiring("slot", [new Member("slot", "Blueprint", "Reference", "environment.slot.name")]),
            new Wiring("size_class", [new Member("size_class", "Spec", "Reference", "environment.outputs.tier")], Shot: $"{prefix}-input-size-class"),
            new Wiring("tags", [new Member("tags", "Blueprint", "Fixed value", Map: [("managed-by", "lembos")])]),
            .. own
        ]);

        // The replication group is written with no user groups and read back with an empty list of them, so a drift
        // check would find a change no one made.
        await DriftIgnoreAsync(blueprint, version, "aws_elasticache_replication_group", "user_group_ids");

        await PublishBlueprintAsync(blueprint, version, prefix);
    }

    // ── kubernetes/service ──

    private async Task ServiceAsync()
    {
        var blueprint = await CreateBlueprintAsync("kubernetes", "service", "Component", "Helm",
            "The golden path for an HTTP service: deployment, service, ingress, autoscaler.",
            "walkthrough-new-blueprint");

        const string version = "1.0.0";
        const string prefix = "walkthrough-service";

        await DraftAsync(blueprint, version, $"Northwind's service chart {version}.");
        await SourceAsync(blueprint, version, $"{Charts}/service", version, prefix);
        await ToolAsync(blueprint, version, HelmVersion);
        await RunsOnAsync(blueprint, version, "aws/landing-zone", prefix);
        await ImportAsync(blueprint, version, 0, "Inputs", prefix);

        // The platform's own: what the component and its environment are, the build being rolled out, and how the
        // environment publishes a service.
        await WireAsync(blueprint, version,
        [
            new Wiring("lembos",
            [
                new Member("component", "Blueprint", "Reference", "component.qualifiedName"),
                new Member("environment", "Blueprint", "Reference", "environment.name"),
                new Member("slot", "Blueprint", "Reference", "environment.slot.name")
            ], Shot: $"{prefix}-input-lembos"),
            new Wiring("image",
            [
                new Member("repository", "Blueprint", "Reference", "artifact.repository"),
                new Member("tag", "Blueprint", "Reference", "artifact.tag"),
                new Member("digest", "Blueprint", "Reference", "artifact.digest")
            ]),
            new Wiring("sizeClass", [new Member("sizeClass", "Spec", "Reference", "environment.outputs.tier")]),
            // Whether there is an ingress is the spec's; its class and host default to the environment's. The host names
            // the slot, so two slots of one environment, which share its domain, never answer for each other.
            new Wiring("ingress",
            [
                new Member("className", "Spec", "Reference", "environment.outputs.ingressClass"),
                new Member("host", "Spec", "Template", "{{ component.name }}-{{ environment.slot.name }}.{{ environment.outputs.ingress_domain }}")
            ], Shot: $"{prefix}-input-ingress")
        ]);

        const string service = "{{ component.namespace }}-{{ component.name }}-{{ environment.slot.name }}";
        await OutputsAsync(blueprint, version,
        [
            new Output("serviceName", "Template", service, "The Service the chart installs."),
            new Output("clusterEndpoint", "Template", $"{service}.{{{{ release.namespace }}}}.svc.cluster.local",
                "The service's in-cluster DNS name.", $"{prefix}-output"),
            new Output("ingressHost", "Reference", "values.ingress.host", "Absent when no port is public."),
            new Output("url", "Template", "http://{{ values.ingress.host }}{{ environment.outputs.ingressPortSuffix }}",
                "The address it answers at from outside. Absent when no port is public."),
            new Output("clusterIp", "Object field", $"v1|Service|{service}|.spec.clusterIP",
                "The service's address inside the cluster, as Kubernetes gave it.")
        ]);

        await PublishBlueprintAsync(blueprint, version, prefix);
    }

    // ── A blueprint version, a section at a time ──

    private async Task<string> CreateBlueprintAsync(string @namespace, string name, string type, string tool, string description, string? shot)
    {
        await _portal.GoAsync("/platform/blueprints?dialog=new");
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Namespace").FillAsync(@namespace);
        await sheet.GetByLabel("Name", new LocatorGetByLabelOptions { Exact = true }).FillAsync(name);
        await _portal.ChooseAsync(sheet, "Type", type);
        await _portal.ChooseAsync(sheet, "Tool", tool);
        await _portal.PickAsync(sheet, "Owner", string.Empty, "Platform");
        await sheet.GetByLabel("Description").FillAsync(description);

        if (shot is not null)
            await _portal.ShotAsync(shot);

        await _portal.ConfirmAsync("Create", 2000);
        return await _portal.LinkAsync("/platform/blueprints", $"{@namespace}/{name}", "/platform/blueprints/");
    }

    private static string VersionPath(string blueprint, string version) => $"{blueprint}?tab=versions&version={version}";

    private async Task DraftAsync(string blueprint, string version, string notes)
    {
        await _portal.GoAsync($"{blueprint}?tab=versions&dialog=new-version");
        await _portal.Sheet.GetByLabel("Version tag").FillAsync(version);
        await _portal.Sheet.GetByLabel("Notes").FillAsync(notes);
        await _portal.ConfirmAsync("Start draft", 2000);
    }

    /// <summary>The module or chart, from Northwind's registry, saved once the worker has fetched it.</summary>
    private async Task SourceAsync(string blueprint, string version, string image, string tag, string prefix, string dialog = "edit-source", string section = "The artifact")
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog={dialog}&for={version}");
        var sheet = _portal.Sheet;
        await _portal.ChooseAsync(sheet, "Source", "OCI registry");
        await sheet.GetByLabel("Registry").FillAsync("ghcr.io");
        await sheet.GetByLabel("Image").FillAsync(image);
        await sheet.GetByLabel("Tag").FillAsync(tag);
        await _portal.ShotAsync(dialog == "edit-source" ? $"{prefix}-source" : $"{prefix}-slot-source");
        // The sheet stays while the platform fetches it; the version page says when it has.
        await _portal.ActAsync("Check and save");

        await _portal.UntilAsync(VersionPath(blueprint, version),
            text => Segment(text, section) is { Length: > 0 } artifact && !artifact.Contains("No source") && !artifact.Contains("Checking"),
            $"Fetching {image} {tag}");
    }

    /// <summary>The tool the version is applied with, pinned; for a module, also where its state is kept.</summary>
    private async Task ToolAsync(string blueprint, string version, string toolVersion, string? state = null)
    {
        await UntilSavedAsync($"The tool sheet of {version}", () => ToolOnceAsync(blueprint, version, toolVersion, state));
    }

    /// <summary>
    /// A sheet filled and saved, again from the start where what it edits changed after it opened: the worker can still
    /// be recording what it read from a source it checked.
    /// </summary>
    private async Task UntilSavedAsync(string what, Func<Task<bool>> once)
    {
        for (var attempt = 1; !await once(); attempt++)
        {
            if (attempt == 4)
                Assert.Fail($"{what} kept being changed under it.");

            await _portal.Page.WaitForTimeoutAsync(3000);
        }
    }

    private async Task<bool> ToolOnceAsync(string blueprint, string version, string toolVersion, string? state)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-tool&for={version}");
        var sheet = _portal.Sheet;

        if (state is not null)
        {
            await _portal.ChooseAsync(sheet, "State", state);
            // Kept under the environment's own AWS target, in the state bucket it names.
            // Offered from the module's provider reading once it lands, and free text before it: typed, then picked
            // where it is offered.
            var key = sheet.GetByLabel("Keeps state under", new LocatorGetByLabelOptions { Exact = true });
            await key.ClickAsync();
            await key.FillAsync("aws");
            await _portal.Page.WaitForTimeoutAsync(1000);
            var keyOffered = _portal.Page.Locator(".mud-popover-open .mud-list-item", new PageLocatorOptions { HasText = "aws" }).First;

            if (await keyOffered.CountAsync() > 0)
                await keyOffered.ClickAsync();
            else
                await _portal.Page.Keyboard.PressAsync("Tab");

            await _portal.Page.WaitForTimeoutAsync(500);
        }

        var pin = sheet.GetByLabel("Pin a tool version");

        if (!await pin.IsCheckedAsync())
            await pin.CheckAsync(new LocatorCheckOptions { Force = true });

        var field = sheet.Locator("div.mud-input-control:has(label:text-is(\"Tool version\"))").First;
        await field.WaitForAsync(new LocatorWaitForOptions { Timeout = 30_000 });
        await field.ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(800);

        // The versions are read from the publisher's releases as the field opens, and only the newest are offered until
        // the field is typed into — so it is typed into once it takes input.
        var input = field.Locator("input").First;

        // The list can arrive after the typing and render over it, so the typing is repeated until the version is offered.
        var offered = _portal.Page.Locator(".mud-popover-open .mud-list-item", new PageLocatorOptions { HasText = toolVersion }).First;

        for (var attempt = 0; attempt < 10 && await offered.CountAsync() == 0; attempt++)
        {
            for (var wait = 0; wait < 30 && !await input.IsEditableAsync(); wait++)
                await _portal.Page.WaitForTimeoutAsync(1000);

            await field.ClickAsync();
            await input.FillAsync(string.Empty);
            await input.PressSequentiallyAsync(toolVersion, new LocatorPressSequentiallyOptions { Delay = 50 });
            await _portal.Page.WaitForTimeoutAsync(2000);
        }

        await offered.ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(500);
        return await _portal.ConfirmUnlessChangedAsync("Save");
    }

    /// <summary>
    /// The inputs and outputs the module or chart declares, read in one import: the <paramref name="nth"/> "Import
    /// inputs and outputs" on the page — the version's own level first, then the slot level. Done once
    /// <paramref name="section"/>, the level's inputs, lists what was read.
    /// </summary>
    private async Task ImportAsync(string blueprint, string version, int nth, string section, string? prefix)
    {
        var path = VersionPath(blueprint, version);
        await _portal.GoAsync(path, 2500);
        await _portal.Page.GetByRole(AriaRole.Button, new PageGetByRoleOptions { Name = "Import inputs and outputs" }).Nth(nth).ClickAsync();
        await _portal.SettleAsync(1000);

        if (prefix is not null)
            await _portal.ShotAsync($"{prefix}-import");

        await _portal.ConfirmAsync("Import", 2000);

        await _portal.UntilAsync(path,
            text => SummaryOf(text, section) is { Length: > 0 } summary && !summary.Contains("nothing", StringComparison.OrdinalIgnoreCase),
            $"Importing {section.ToLowerInvariant()}");

        if (prefix is not null)
            await _portal.ShotAsync($"{prefix}-inputs", fullPage: true);
    }

    /// <summary>
    /// Each input as the blueprint answers it: who provides each place, and the answer — a reference, a template, a
    /// fixed value, a derivation — or the whole input left to the environment or the spec.
    /// </summary>
    private async Task WireAsync(string blueprint, string version, Wiring[] wiring, bool slot = false)
    {
        // MudBlazor nests a select in a select, and Blazor renders again after every choice, so each member's outermost
        // provider and answer selects are tagged again before each choice is made.
        const string Tag = """
            root => {
              const outer = [...root.querySelectorAll("div.mud-select")].filter(el => !el.parentElement.closest("div.mud-select"))
              let member = null
              for (const el of outer) {
                const who = el.querySelector('[aria-label^="Who provides "]')?.getAttribute("aria-label")
                if (who) { member = who.slice("Who provides ".length); el.dataset.wire = `p-${member}`; continue }
                if (member && el.querySelector('[aria-label="What the blueprint answers"]')) { el.dataset.wire = `s-${member}`; continue }
              }
            }
            """;

        var path = VersionPath(blueprint, version);

        foreach (var (input, members, whole, shot) in wiring)
        {
            await _portal.GoAsync($"{path}&dialog={(slot ? "edit-slot-input" : "edit-input")}&for={version}%7C{input}", 2000);
            var sheet = _portal.Sheet;

            // An object is imported as one value; wiring its members one at a time asks for them "Per property".
            var byProperty = !whole && members.Any(member => member.Name != input);
            var radio = sheet.GetByRole(AriaRole.Radio, new LocatorGetByRoleOptions { Name = whole ? "Whole" : "Per property" });

            if ((whole || byProperty) && await radio.CountAsync() > 0 && !await radio.IsCheckedAsync())
            {
                await radio.CheckAsync(new LocatorCheckOptions { Force = true });
                await _portal.Page.WaitForTimeoutAsync(800);
            }

            foreach (var member in members)
            {
                // A property's card is closed until opened, one at a time, and its provider is inside it.
                var open = sheet.GetByRole(AriaRole.Button, new LocatorGetByRoleOptions { Name = $"Open {member.Name}", Exact = true });

                if (byProperty && await open.CountAsync() > 0)
                {
                    await open.First.ClickAsync();
                    await _portal.Page.WaitForTimeoutAsync(600);
                }

                await sheet.EvaluateAsync(Tag);
                await SelectAsync(sheet.Locator($"[data-wire=\"p-{member.Name}\"]"), member.Provider);

                if (member.Shape is not null)
                {
                    await sheet.EvaluateAsync(Tag);
                    await SelectAsync(sheet.Locator($"[data-wire=\"s-{member.Name}\"]"), member.Shape);
                }

                if (member.Derived is not null)
                    await SelectAsync(sheet.Locator("div.mud-select:has([aria-label=\"Derivation\"])").Last, member.Derived);

                if (member.Text is not null || member.Map is not null)
                    await AnswerAsync(sheet, member);
            }

            if (shot is not null)
                await _portal.ShotAsync(shot);

            await _portal.ConfirmAsync("Save");
        }
    }

    /// <summary>The blueprint's answer: a reference or a template chosen as it is offered, or a fixed value typed.</summary>
    private async Task AnswerAsync(ILocator sheet, Member member)
    {
        if (member is { Shape: "Fixed value", Map: { } map })
        {
            await _portal.FillMapAsync(sheet, map, first: true);
            await _portal.Page.WaitForTimeoutAsync(800);
            return;
        }

        if (member.Shape == "Fixed value")
        {
            var value = sheet.GetByLabel("Value", new LocatorGetByLabelOptions { Exact = true }).Last;
            await value.FillAsync(member.Text!);
            await _portal.Page.Keyboard.PressAsync("Tab");
            await _portal.Page.WaitForTimeoutAsync(400);
            return;
        }

        var field = sheet.GetByRole(AriaRole.Combobox, new LocatorGetByRoleOptions { Name = member.Shape == "Template" ? "Template" : "Reference" }).Last;
        await field.ClickAsync();
        await field.FillAsync(member.Text!);
        await _portal.Page.WaitForTimeoutAsync(700);

        var offered = _portal.Page.Locator(".mud-popover-open .mud-list-item", new PageLocatorOptions { HasText = member.Text }).First;

        if (await offered.CountAsync() > 0)
            await offered.ClickAsync();
        else
            await _portal.Page.Keyboard.PressAsync("Tab");

        await _portal.Page.WaitForTimeoutAsync(400);
    }

    private async Task SelectAsync(ILocator select, string option)
    {
        await select.ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(400);
        await _portal.Page.Locator(".mud-popover-open .mud-list-item", new PageLocatorOptions { HasText = option }).First.ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(400);
    }

    /// <summary>Outputs a chart's blueprint maps, read by template from what it was installed with.</summary>
    private async Task OutputsAsync(string blueprint, string version, Output[] outputs)
    {
        foreach (var (name, publisher, text, description, shot) in outputs)
        {
            await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-output&for={version}%7Cnew");
            var dialog = _portal.Sheet;
            await dialog.GetByRole(AriaRole.Textbox, new LocatorGetByRoleOptions { Name = "Name" }).FillAsync(name);
            await dialog.GetByRole(AriaRole.Textbox, new LocatorGetByRoleOptions { Name = "Description" }).FillAsync(description);
            await SelectAsync(dialog.Locator("div.mud-select:has([aria-label=\"Publisher\"])").Last, publisher);
            await _portal.Page.WaitForTimeoutAsync(200);

            if (publisher == "Object field")
            {
                // An object the chart installs, read once it is: "apiVersion|kind|name|field".
                var parts = text.Split('|');
                await dialog.GetByLabel("API version", new() { Exact = true }).FillAsync(parts[0]);
                await dialog.GetByLabel("Kind", new() { Exact = true }).FillAsync(parts[1]);
                await dialog.GetByLabel("Object name", new() { Exact = true }).FillAsync(parts[2]);
                await dialog.GetByLabel("Field path", new() { Exact = true }).FillAsync(parts[3]);
                await _portal.Page.Keyboard.PressAsync("Tab");
                await _portal.Page.WaitForTimeoutAsync(600);
            }
            else
            {
                var read = dialog.GetByLabel(new Regex("Read from|Template")).Last;
                await read.ClickAsync();
                await read.FillAsync(text);
                await _portal.Page.WaitForTimeoutAsync(400);
                await _portal.Page.Keyboard.PressAsync("Tab");
                await _portal.Page.WaitForTimeoutAsync(600);
            }

            if (shot is not null)
                await _portal.ShotAsync(shot);

            await _portal.ConfirmAsync("Add");
        }
    }

    /// <summary>Outputs an environment blueprint promises and each environment answers: published by "Environment".</summary>
    private async Task DeclareOutputsAsync(string blueprint, string version, Declared[] outputs, string shot)
    {
        foreach (var (name, description) in outputs)
        {
            await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-output&for={version}%7Cnew");
            var dialog = _portal.Sheet;
            await dialog.GetByRole(AriaRole.Textbox, new LocatorGetByRoleOptions { Name = "Name" }).FillAsync(name);
            await dialog.GetByRole(AriaRole.Textbox, new LocatorGetByRoleOptions { Name = "Description" }).FillAsync(description);
            await SelectAsync(dialog.Locator("div.mud-select:has([aria-label=\"Publisher\"])").Last, "Environment");
            await _portal.Page.WaitForTimeoutAsync(400);

            if (name == "tier")
                await _portal.ShotAsync(shot);

            await _portal.ConfirmAsync("Add");
        }
    }

    /// <summary>
    /// The target each slot becomes: a Kubernetes cluster reached by an EKS token, its connection read from what the
    /// environment and the slot built.
    /// </summary>
    private async Task GenerateTargetAsync(string blueprint, string version, (string Field, string Reference)[] connection, string shot)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-target&for={version}%7Cnew", 2000);
        var sheet = _portal.Sheet;
        await _portal.ChooseAsync(sheet, "Target", "Kubernetes cluster");
        await _portal.ChooseAsync(sheet, "Level", "Slot");
        await _portal.ChooseAsync(sheet, "Reached by", "EksIamTokenExchange");
        await _portal.Page.WaitForTimeoutAsync(800);

        foreach (var (field, reference) in connection)
        {
            var box = sheet.GetByLabel(field, new LocatorGetByLabelOptions { Exact = true });
            await box.ClickAsync();
            await box.FillAsync(reference);
            await _portal.Page.WaitForTimeoutAsync(600);

            var offered = _portal.Page.Locator(".mud-popover-open .mud-list-item", new PageLocatorOptions { HasText = reference }).First;

            if (await offered.CountAsync() > 0)
                await offered.ClickAsync();
            else
                await _portal.Page.Keyboard.PressAsync("Tab");

            await _portal.Page.WaitForTimeoutAsync(400);
        }

        await _portal.ShotAsync(shot);
        await _portal.ConfirmAsync("Add");
    }

    /// <summary>The landing zone's slot level: a module of its own, applied at every slot over the environment level.</summary>
    private async Task SlotLevelAsync(string blueprint, string version, string tool, string toolVersion, string image, string tag, string prefix)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-slot-level&for={version}");
        var level = _portal.Sheet.GetByLabel("Each slot builds something of its own");

        if (!await level.IsCheckedAsync())
            await level.CheckAsync(new LocatorCheckOptions { Force = true });

        await _portal.Page.WaitForTimeoutAsync(1000);
        await _portal.ConfirmAsync("Save");

        await SourceAsync(blueprint, version, image, tag, prefix, "edit-slot-source", "Slot artifact");

        // Pinned once its source is in, and left with Tab: the field keeps what was typed only when it loses focus.
        await UntilSavedAsync($"The slot level of {version}", async () =>
        {
            await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-slot-level&for={version}", 2500);
            await _portal.Sheet.GetByLabel($"{tool} version").FillAsync(toolVersion);
            await _portal.Page.Keyboard.PressAsync("Tab");
            await _portal.Page.WaitForTimeoutAsync(500);
            return await _portal.ConfirmUnlessChangedAsync("Save");
        });

        await _portal.GoAsync(VersionPath(blueprint, version), 2000);
        Assert.DoesNotContain($"No {tool} version", await _portal.TextAsync(), $"The slot level of {version} is not pinned to {tool} {toolVersion}.");
    }

    /// <summary>A dimension every slot of an environment built from this version must name.</summary>
    private async Task DimensionAsync(string blueprint, string version, string name, string description, string shot)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-dimension&for={version}%7Cnew", 2000);
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Dimension", new() { Exact = true }).FillAsync(name);
        await sheet.GetByLabel("Description", new() { Exact = true }).FillAsync(description);
        await _portal.Page.WaitForTimeoutAsync(400);
        await _portal.ShotAsync(shot);
        await _portal.ConfirmAsync("Add");
    }

    /// <summary>Attributes a drift check leaves alone on one type of resource the module builds.</summary>
    private async Task DriftIgnoreAsync(string blueprint, string version, string resourceType, string attributes)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-drift-ignore&for={version}%7Cnew", 2000);
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Resource type", new() { Exact = true }).FillAsync(resourceType);
        await sheet.GetByLabel("Attributes", new() { Exact = true }).FillAsync(attributes);
        await _portal.Page.Keyboard.PressAsync("Tab");
        await _portal.Page.WaitForTimeoutAsync(400);
        await _portal.ConfirmAsync("Save");
    }

    private async Task RunsOnAsync(string blueprint, string version, string environmentBlueprint, string prefix)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-environments&for={version}");
        await _portal.Sheet.Locator(".mud-checkbox", new LocatorLocatorOptions { HasText = environmentBlueprint }).First
            .Locator("input").CheckAsync(new LocatorCheckOptions { Force = true });
        await _portal.Page.WaitForTimeoutAsync(500);
        await _portal.ShotAsync($"{prefix}-runs-on");
        await _portal.ConfirmAsync("Save");
    }

    private async Task PublishBlueprintAsync(string blueprint, string version, string prefix)
    {
        var path = VersionPath(blueprint, version);
        await _portal.GoAsync(path, 2000);
        await _portal.ShotAsync($"{prefix}-draft", fullPage: true);

        await _portal.GoAsync($"{path}&dialog=publish-version&for={version}");
        await _portal.ShotAsync($"{prefix}-publish");
        await _portal.Sheet.GetByRole(AriaRole.Button, new LocatorGetByRoleOptions { NameRegex = new Regex("^publish", RegexOptions.IgnoreCase) }).Last.ClickAsync();
        await _portal.SettleAsync(2500);

        Assert.AreEqual(0, await _portal.Sheet.CountAsync(), $"Publishing {version} left its sheet open.");

        await _portal.GoAsync(path);
        StringAssert.Contains(await _portal.TextAsync(), $"{version} | current");
        await _portal.ShotAsync($"{prefix}-published");
    }

    /// <summary>
    /// What a draft's "Before it can be published" says of one section — <c>15 inputs.</c>, <c>Takes nothing.</c> — the
    /// first time the page names it; empty where it does not.
    /// </summary>
    private static string SummaryOf(string text, string section)
    {
        var at = text.IndexOf($"| {section} | ", StringComparison.Ordinal);

        if (at < 0)
            return string.Empty;

        var start = at + section.Length + 5;
        var end = text.IndexOf(" | ", start, StringComparison.Ordinal);
        return text[start..(end < 0 ? text.Length : end)];
    }

    /// <summary>The text from <paramref name="start"/> up to <paramref name="end"/>, or 400 characters on; empty where absent.</summary>
    private static string Segment(string text, string start, string? end = null)
    {
        var at = text.IndexOf(start, StringComparison.Ordinal);

        if (at < 0)
            return string.Empty;

        var stop = end is null ? -1 : text.IndexOf(end, at + start.Length, StringComparison.Ordinal);
        return text[at..(stop > 0 ? stop : Math.Min(text.Length, at + 400))];
    }
}
