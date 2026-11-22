using System.Text.RegularExpressions;
using Microsoft.Playwright;

namespace Lembos.Deploy.Walkthrough;

public sealed partial class Walkthrough
{
    // The platform's default Helm: the quickstart's k3s is 1.36, past the 1.31 that 3.16, the one before, supports.
    private const string HelmVersion = "3.22.1";
    private const string Charts = "lembosproj/northwind/charts";

    private string _landingZone = null!;

    /// <summary>One place of an input: who provides it, and what the blueprint answers there.</summary>
    private sealed record Member(string Name, string Provider, string? Shape = null, string? Text = null, string? Derived = null);

    /// <summary>How an input is wired: member by member, or whole.</summary>
    private sealed record Wiring(string Input, Member[] Members, bool Whole = false, string? Shot = null);

    /// <summary>An output a chart's blueprint maps, and where it is read from.</summary>
    private sealed record Output(string Name, string Publisher, string Text, string Description, string? Shot = null);

    // ── platform/web-service ──

    private async Task WebServiceAsync()
    {
        var blueprint = await CreateBlueprintAsync("web-service", null,
            "A web service from a container image: a Deployment, a Service, and an Ingress for public ports.",
            "walkthrough-new-blueprint");

        const string version = "2.8.0";
        const string prefix = "walkthrough-web-service";

        await DraftAsync(blueprint, version, $"Northwind's web-service chart {version}.");
        await SourceAsync(blueprint, version, "web-service", prefix);
        await ToolAsync(blueprint, version);
        await ImportAsync(blueprint, version, 0, "Inputs", prefix);

        // The platform's own: what the component and its environment are, and the build being rolled out.
        await WireAsync(blueprint, version,
        [
            new("lembos",
            [
                new("component", "Blueprint", "Reference", "component.qualifiedName"),
                new("environment", "Blueprint", "Reference", "environment.name"),
                new("stamp", "Blueprint", "Reference", "environment.slot.name"),
                new("specVersion", "Blueprint", "Reference", "spec.version")
            ], Shot: $"{prefix}-input-lembos"),
            new("image",
            [
                new("repository", "Blueprint", "Reference", "artifact.repository"),
                new("tag", "Blueprint", "Reference", "artifact.tag"),
                new("digest", "Blueprint", "Reference", "artifact.digest")
            ])
        ]);

        // The chart's table of what each size means: the platform's, not a component's to choose.
        await RemoveInputAsync(blueprint, version, "sizes");

        const string service = "{{ component.namespace }}-{{ component.name }}-{{ environment.slot.name }}.{{ release.namespace }}.svc";
        await OutputsAsync(blueprint, version,
        [
            new("clusterEndpoint", "Template", service,
                "Where another component in the slot calls it: the service's in-cluster name, answering on port 80.", $"{prefix}-output"),
            new("url", "Template", $"http://{service}", "The same, as a URL.")
        ]);

        await PublishBlueprintAsync(blueprint, version, prefix);
    }

    // ── platform/cluster-landing-zone ──

    private async Task LandingZoneAsync()
    {
        _landingZone = await CreateBlueprintAsync("cluster-landing-zone", "Environment",
            "An environment on a cluster that already exists: the operators its data services are built by, and a "
            + "namespace with its own PostgreSQL cluster per slot.",
            "walkthrough-new-landing-zone");

        const string version = "1.1.0";
        const string prefix = "walkthrough-landing-zone";

        await DraftAsync(_landingZone, version, $"Northwind's cluster-landing-zone chart {version}, with cluster-slot {version} at each slot.");
        await SourceAsync(_landingZone, version, "cluster-landing-zone", prefix);
        await ToolAsync(_landingZone, version);
        await SlotLevelAsync(_landingZone, version, prefix);
        await ImportAsync(_landingZone, version, 0, "Inputs", null);
        await ImportAsync(_landingZone, version, 2, "Slot inputs", null);

        // The operators' own settings are the chart's business; what is left is the image every cache runs.
        await RemoveInputAsync(_landingZone, version, "cloudnative-pg");
        await RemoveInputAsync(_landingZone, version, "redis-operator");

        await WireAsync(_landingZone, version,
        [
            new("stage", [new("stage", "Blueprint", "Reference", "environment.stage")]),
            new("dimensions", [new("dimensions", "Blueprint", "Derived", Derived: "slotDimensions")]),
            new("quota", [new("quota", "Environment")], Whole: true),
            new("postgres", [new("postgres", "Environment")], Whole: true, Shot: $"{prefix}-input-postgres")
        ]);

        // What it promises whatever runs on it: read from its own values, so they cannot say other than what it installed.
        await OutputsAsync(_landingZone, version,
            [new("redis_image", "Reference", "values.redis.image", "The Redis image every cache in this environment runs.")]);
        await OutputsAsync(_landingZone, version,
            [new("postgres_cluster", "Reference", "values.postgres.name", "The slot's PostgreSQL cluster, which a database resource is created in.", $"{prefix}-output-postgres")],
            "edit-slot-output");

        await PublishBlueprintAsync(_landingZone, version, prefix);
    }

    // ── platform/postgres-database and platform/redis-instance ──

    private async Task ResourceBlueprintsAsync()
    {
        var postgres = await CreateBlueprintAsync("postgres-database", "Resource",
            "A database in the slot's PostgreSQL cluster, for a component that needs its own.", null);

        await ResourceBlueprintAsync(postgres, "postgres-database", "walkthrough-postgres",
            new("cluster", [new("cluster", "Blueprint", "Reference", "environment.outputs.postgres_cluster")], Shot: "walkthrough-postgres-input-cluster"),
            [
                // Host and port, as a binding's endpoint is everywhere: the database's name is in the url.
                new("endpoint", "Template", "{{ values.cluster }}-rw.{{ release.namespace }}.svc:5432",
                    "Where the database is: the slot cluster's read-write service, host and port.", "walkthrough-postgres-output"),
                new("url", "Template", "postgresql://{{ values.owner }}@{{ values.cluster }}-rw.{{ release.namespace }}.svc:5432/{{ release.name }}",
                    "How to connect, without the password: that is in the secret secret_ref names."),
                new("secret_ref", "Template", "{{ values.cluster }}-app", "The Secret holding the credentials. Never the credentials.")
            ]);

        var redis = await CreateBlueprintAsync("redis-instance", "Resource",
            "A Redis instance in the slot, for a component that needs a cache.", null);

        await ResourceBlueprintAsync(redis, "redis-instance", "walkthrough-redis",
            new("image", [new("image", "Blueprint", "Reference", "environment.outputs.redis_image")], Shot: "walkthrough-redis-input-image"),
            [
                new("endpoint", "Template", "{{ release.name }}.{{ release.namespace }}.svc:6379", "Where the cache is: its own service in the slot."),
                new("url", "Template", "redis://{{ release.name }}.{{ release.namespace }}.svc:6379",
                    "How to connect. The instance asks no password inside its slot.", "walkthrough-redis-output")
            ]);
    }

    /// <summary>
    /// A resource blueprint that runs only on the landing zone: naming it is what lets it read what the landing zone
    /// publishes, and what keeps it from an environment that would not have the operator it needs (ADR014).
    /// </summary>
    private async Task ResourceBlueprintAsync(string blueprint, string chart, string prefix, Wiring fromEnvironment, Output[] outputs)
    {
        const string version = "1.0.0";

        await DraftAsync(blueprint, version, $"Northwind's {chart} chart {version}.");
        await SourceAsync(blueprint, version, chart, prefix);
        await ToolAsync(blueprint, version);
        await RunsOnAsync(blueprint, version, "cluster-landing-zone", prefix);
        await ImportAsync(blueprint, version, 0, "Inputs", null);
        await WireAsync(blueprint, version, [fromEnvironment]);
        await OutputsAsync(blueprint, version, outputs);
        await PublishBlueprintAsync(blueprint, version, prefix);
    }

    // ── A blueprint version, a section at a time ──

    private async Task<string> CreateBlueprintAsync(string name, string? type, string description, string? shot)
    {
        await _portal.GoAsync("/platform/blueprints?dialog=new");
        var sheet = _portal.Sheet;
        await sheet.GetByLabel("Namespace").FillAsync("platform");
        await sheet.GetByLabel("Name", new() { Exact = true }).FillAsync(name);

        if (type is not null)
            await _portal.ChooseAsync(sheet, "Type", type);

        await _portal.ChooseAsync(sheet, "Provisioner", "Helm");
        await _portal.PickAsync(sheet, "Owner", string.Empty, "Platform");
        await sheet.GetByLabel("Description").FillAsync(description);

        if (shot is not null)
            await _portal.ShotAsync(shot);

        await _portal.ConfirmAsync("Create", 2000);
        return await _portal.LinkAsync("/platform/blueprints", $"platform/{name}", "/platform/blueprints/");
    }

    private static string VersionPath(string blueprint, string version) => $"{blueprint}?tab=versions&version={version}";

    private async Task DraftAsync(string blueprint, string version, string notes)
    {
        await _portal.GoAsync($"{blueprint}?tab=versions&dialog=new-version");
        await _portal.Sheet.GetByLabel("Version tag").FillAsync(version);
        await _portal.Sheet.GetByLabel("Notes").FillAsync(notes);
        await _portal.ConfirmAsync("Start draft", 2000);
    }

    /// <summary>The chart, from Northwind's registry, saved once the worker has fetched it.</summary>
    private async Task SourceAsync(string blueprint, string version, string chart, string prefix)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-source&for={version}");
        var sheet = _portal.Sheet;
        await _portal.ChooseAsync(sheet, "Source", "OCI registry");
        await sheet.GetByLabel("Registry").FillAsync("ghcr.io");
        await sheet.GetByLabel("Image").FillAsync($"{Charts}/{chart}");
        await sheet.GetByLabel("Tag").FillAsync(version);
        await _portal.ShotAsync($"{prefix}-source");
        // The sheet stays while the platform fetches the chart; the version page says when it has.
        await _portal.ActAsync("Check and save");

        await _portal.UntilAsync(VersionPath(blueprint, version),
            text => SummaryOf(text, "The artifact") is { Length: > 0 } artifact && !artifact.Contains("No source") && !artifact.Contains("Checking"),
            $"Fetching {chart} {version}");
    }

    /// <summary>The Helm the version is applied with, pinned so the same recipe applies the same way later.</summary>
    private async Task ToolAsync(string blueprint, string version)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-tool&for={version}");
        var sheet = _portal.Sheet;
        var pin = sheet.Locator("input[type=checkbox]").First;

        if (!await pin.IsCheckedAsync())
            await pin.CheckAsync(new() { Force = true });

        var field = sheet.Locator("div.mud-input-control:has(label:text-is(\"Tool version\"))").First;
        await field.WaitForAsync(new() { Timeout = 30_000 });
        await field.ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(800);

        // The versions are read from Helm's releases as the field opens, and only the newest fifty are offered until
        // the field is typed into — so it is typed into once it takes input.
        var input = field.Locator("input").First;

        // The list can arrive after the typing and render over it, so the typing is repeated until the version is offered.
        var offered = _portal.Page.Locator(".mud-popover-open .mud-list-item", new() { HasText = HelmVersion }).First;

        for (var attempt = 0; attempt < 10 && await offered.CountAsync() == 0; attempt++)
        {
            for (var wait = 0; wait < 30 && !await input.IsEditableAsync(); wait++)
                await _portal.Page.WaitForTimeoutAsync(1000);

            await field.ClickAsync();
            await input.FillAsync(string.Empty);
            await input.PressSequentiallyAsync(HelmVersion, new() { Delay = 50 });
            await _portal.Page.WaitForTimeoutAsync(2000);
        }

        await offered.ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(500);
        await _portal.ConfirmAsync("Save");
    }

    /// <summary>
    /// The inputs the chart declares, read from its values and its schema: the <paramref name="nth"/> "Import from
    /// source" on the page — the version's own inputs first, its outputs, then the slot level's.
    /// </summary>
    private async Task ImportAsync(string blueprint, string version, int nth, string section, string? prefix)
    {
        var path = VersionPath(blueprint, version);
        await _portal.GoAsync(path, 2500);
        await _portal.Page.GetByRole(AriaRole.Button, new() { NameRegex = new Regex("import from source", RegexOptions.IgnoreCase) }).Nth(nth).ClickAsync();
        await _portal.SettleAsync(1000);

        if (prefix is not null)
            await _portal.ShotAsync($"{prefix}-import");

        await _portal.ConfirmAsync("Import", 2000);

        await _portal.UntilAsync(path,
            text => SummaryOf(text, section) is { Length: > 0 } inputs && !inputs.StartsWith("Takes nothing", StringComparison.Ordinal),
            $"Importing {section.ToLowerInvariant()}");

        if (prefix is not null)
            await _portal.ShotAsync($"{prefix}-inputs", fullPage: true);
    }

    /// <summary>
    /// Each input as the blueprint answers it: who provides each place, and the answer — a reference, a derivation —
    /// or the whole input left to the environment.
    /// </summary>
    private async Task WireAsync(string blueprint, string version, Wiring[] wiring)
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
            await _portal.GoAsync(path, 2000);
            await _portal.Page.GetByRole(AriaRole.Button, new() { Name = $"Edit {input}", Exact = true }).First.ClickAsync();
            await _portal.SettleAsync(1200);
            var sheet = _portal.Sheet;

            if (whole)
            {
                await sheet.GetByRole(AriaRole.Radio, new() { Name = "Whole" }).CheckAsync(new() { Force = true });
                await _portal.Page.WaitForTimeoutAsync(800);
            }

            foreach (var member in members)
            {
                await sheet.EvaluateAsync(Tag);
                await SelectAsync(sheet.Locator($"[data-wire=\"p-{member.Name}\"]"), member.Provider);

                if (member.Shape is not null)
                {
                    await sheet.EvaluateAsync(Tag);
                    await SelectAsync(sheet.Locator($"[data-wire=\"s-{member.Name}\"]"), member.Shape);
                }

                if (member.Derived is not null)
                    await SelectAsync(sheet.Locator("div.mud-select:has([aria-label=\"Derivation\"])").Last, member.Derived);

                if (member.Text is not null)
                {
                    var reference = sheet.GetByRole(AriaRole.Combobox, new() { Name = "Reference" }).Last;
                    await reference.ClickAsync();
                    await reference.FillAsync(member.Text);
                    await _portal.Page.WaitForTimeoutAsync(700);

                    var offered = _portal.Page.Locator(".mud-popover-open .mud-list-item", new() { HasText = member.Text }).First;

                    if (await offered.CountAsync() > 0)
                        await offered.ClickAsync();
                    else
                        await _portal.Page.Keyboard.PressAsync("Enter");

                    await _portal.Page.WaitForTimeoutAsync(400);
                }
            }

            if (shot is not null)
                await _portal.ShotAsync(shot);

            await _portal.ConfirmAsync("Save");
        }
    }

    private async Task SelectAsync(ILocator select, string option)
    {
        await select.ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(400);
        await _portal.Page.Locator(".mud-popover-open .mud-list-item", new() { HasText = option }).First.ClickAsync();
        await _portal.Page.WaitForTimeoutAsync(400);
    }

    private async Task RemoveInputAsync(string blueprint, string version, string input)
    {
        await _portal.GoAsync(VersionPath(blueprint, version), 2000);
        await _portal.Page.GetByRole(AriaRole.Button, new() { Name = $"Edit {input}", Exact = true }).First.ClickAsync();
        await _portal.SettleAsync(1000);
        await _portal.Sheet.GetByRole(AriaRole.Button, new() { Name = "Remove", Exact = true }).ClickAsync();
        await _portal.SettleAsync(1000);

        // A removal is confirmed before it happens.
        var confirm = _portal.Sheet.GetByRole(AriaRole.Button, new() { NameRegex = new Regex("^remove$", RegexOptions.IgnoreCase) });

        if (await confirm.CountAsync() > 0)
        {
            await confirm.Last.ClickAsync();
            await _portal.SettleAsync(1500);
        }
    }

    /// <summary>Outputs a chart's blueprint maps — its own level's, or with <paramref name="sheet"/> the slot level's.</summary>
    private async Task OutputsAsync(string blueprint, string version, Output[] outputs, string sheet = "edit-output")
    {
        foreach (var (name, publisher, text, description, shot) in outputs)
        {
            await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog={sheet}&for={version}%7Cnew");
            var dialog = _portal.Sheet;
            await dialog.GetByRole(AriaRole.Textbox, new() { Name = "Name" }).FillAsync(name);
            await dialog.GetByRole(AriaRole.Textbox, new() { Name = "Description" }).FillAsync(description);
            await SelectAsync(dialog.Locator("div.mud-select:has([aria-label=\"Publisher\"])").Last, publisher);
            await _portal.Page.WaitForTimeoutAsync(200);

            var read = dialog.GetByLabel(new Regex("Read from|Template")).Last;
            await read.ClickAsync();
            await read.FillAsync(text);
            await _portal.Page.WaitForTimeoutAsync(400);
            await _portal.Page.Keyboard.PressAsync("Tab");
            await _portal.Page.WaitForTimeoutAsync(600);

            if (shot is not null)
                await _portal.ShotAsync(shot);

            await _portal.ConfirmAsync("Add");
        }
    }

    /// <summary>The landing zone's slot level: cluster-slot, applied at every slot over the environment level.</summary>
    private async Task SlotLevelAsync(string blueprint, string version, string prefix)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-slot-level&for={version}");
        var level = _portal.Sheet.Locator("input[type=checkbox]").First;

        if (!await level.IsCheckedAsync())
            await level.CheckAsync(new() { Force = true });

        await _portal.Page.WaitForTimeoutAsync(1500);
        await _portal.ConfirmAsync("Save");

        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-slot-source&for={version}");
        var sheet = _portal.Sheet;
        await _portal.ChooseAsync(sheet, "Source", "OCI registry");
        await sheet.GetByLabel("Registry").FillAsync("ghcr.io");
        await sheet.GetByLabel("Image").FillAsync($"{Charts}/cluster-slot");
        await sheet.GetByLabel("Tag").FillAsync(version);
        await _portal.ShotAsync($"{prefix}-slot-source");
        // The sheet stays while the platform fetches the chart; the version page says when it has.
        await _portal.ActAsync("Check and save");

        await _portal.UntilAsync(VersionPath(blueprint, version),
            text => Segment(text, "Slot artifact") is var artifact && !artifact.Contains("Checking"),
            $"Fetching cluster-slot {version}");
    }

    private async Task RunsOnAsync(string blueprint, string version, string environmentBlueprint, string prefix)
    {
        await _portal.GoAsync($"{VersionPath(blueprint, version)}&dialog=edit-environments&for={version}");
        await _portal.Sheet.Locator(".mud-checkbox", new() { HasText = environmentBlueprint }).First
            .Locator("input").CheckAsync(new() { Force = true });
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
        await _portal.Sheet.GetByRole(AriaRole.Button, new() { NameRegex = new Regex("^publish", RegexOptions.IgnoreCase) }).Last.ClickAsync();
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
