using System.Text;
using System.Text.Json;
using k8s;
using Lembos.Deploy.Walkthrough;
using Microsoft.Playwright;

namespace Lembos.Deploy.Upgrade;

/// <summary>
/// An installation upgraded from the last release keeps everything it held: its data, its sessions, its secrets and
/// what it built.
/// </summary>
/// <remarks>
/// Two checks with an upgrade between them, which run.sh runs in order: the first on the last release, with the
/// Northwind sample built, records what the installation holds in <c>UPGRADE_STATE</c>; the second, after this checkout
/// is installed over it, compares. Each one reads the lab as it is, so either is inconclusive where the lab is not up.
/// <para>
/// What each comparison proves: the same entities, with the same names and versions, mean the database and its
/// migrations kept the data. A refresh token and a browser session from before that still work mean Identity's and the
/// Portal's keys were kept. Credentials and execution targets that still pass their checks mean the secrets are still
/// readable, since they are encrypted at rest. Placements that still stand as they stood mean the Orchestrator still
/// knows what it built, and that work held for an approval is still held.
/// </para>
/// </remarks>
[TestClass]
public sealed class Upgrade
{
    private const string Namespace = "lembos";

    /// <summary>What a component's or resource's standing is while work holds it. Anything else is where it rests.</summary>
    private static readonly string[] Busy = ["CREATING", "UPDATING", "TEARING_DOWN", "CHECKING"];

    /// <summary>The status of work that has not ended.</summary>
    private static readonly string[] Unfinished = ["PENDING", "WAITING", "RUNNING"];

    private const string EnvironmentPlacements =
        "id qualifiedName foundation { id lifecycle isOutOfDate latestGroupExecution { status } } "
        + "instances { id slotName lifecycle isOutOfDate latestGroupExecution { status } }";

    private const string WorkloadPlacements =
        "id environmentId slotName subjectType hasDrifted standing { status work { status } } environment { qualifiedName }";

    private static readonly JsonSerializerOptions Indented = new() { WriteIndented = true };

    public TestContext TestContext { get; set; } = null!;

    [TestMethod]
    public async Task BeforeTheUpgrade_TheSampleIsBuilt_AndWhatItHoldsIsRecorded()
    {
        var (quickstart, state) = await LabAsync();
        var release = await HelmReleaseAsync(quickstart);
        Progress($"Release {release.Revision} of the chart, {release.Status}. It runs:");
        await LogImagesAsync(quickstart);

        await using var browser = await Browser.LaunchAsync();
        var context = await browser.SignedInAsync(quickstart);
        using var platform = await Platform.SignInAsync(context);
        Progress("Signed in to the Portal, and to the API with the lembos-cli client.");

        Progress("Waiting for the sample's placements to be built…");
        var standing = await SettledAsync(platform, TimeSpan.FromMinutes(45));

        if (!standing.Values.Any(placement => placement.Status is "LIVE" or "CURRENT"))
            Assert.Fail($"The sample built nothing, so the upgrade would keep nothing worth checking: {Count(standing)}");

        Progress("Checking every credential and execution target…");
        var checks = await CheckAllAsync(platform);

        var holdings = await Holdings.ReadAsync(platform);
        Progress($"It holds {string.Join(", ", holdings.Summary())}.");

        await context.StorageStateAsync(new BrowserContextStorageStateOptions { Path = Path.Combine(state, "browser.json") });
        // The refresh token last, since every renewal while reading replaced it.
        var before = new Before(release.Revision, holdings, standing, checks, platform.RefreshToken);
        await File.WriteAllTextAsync(Path.Combine(state, "before.json"), JsonSerializer.Serialize(before, Indented));
        Progress($"Recorded in {state}.");
    }

    [TestMethod]
    public async Task AfterTheUpgrade_NothingIsLost()
    {
        var (quickstart, state) = await LabAsync();
        var path = Path.Combine(state, "before.json");

        if (!File.Exists(path))
            Assert.Inconclusive($"Nothing was recorded before the upgrade: {path} is missing. run.sh runs both checks in order.");

        var before = JsonSerializer.Deserialize<Before>(await File.ReadAllTextAsync(path))!;
        var lost = new List<string>();

        // ── What runs ──

        var release = await HelmReleaseAsync(quickstart);
        Progress($"Release {release.Revision} of the chart, {release.Status}. It runs:");
        await LogImagesAsync(quickstart);

        if (release.Revision <= before.Revision)
            lost.Add($"The chart was not upgraded: the release is still at revision {release.Revision}.");
        else if (release.Status != "deployed")
            lost.Add($"The chart's upgrade is {release.Status}, not deployed.");

        // The services migrate their databases as they start, so one that did not start may have failed its migration:
        // its log says.
        var notRunning = await NotRunningAsync(quickstart, TimeSpan.FromMinutes(3));

        if (notRunning.Count > 0)
            Assert.Fail($"After the upgrade, not everything started:\n- {string.Join("\n- ", notRunning.Concat(lost))}");

        // ── Sessions ──

        var (platform, refused) = await Platform.RefreshAsync(before.RefreshToken);
        await using var browser = await Browser.LaunchAsync();

        if (platform is null)
        {
            lost.Add($"Identity refused the refresh token it issued before the upgrade: {refused}");
            platform = await Platform.SignInAsync(await browser.SignedInAsync(quickstart));
        }
        else
        {
            Progress("The refresh token from before the upgrade still signs in to the API.");
        }

        using var signedIn = platform;

        if (await browser.SessionLostAsync(Path.Combine(state, "browser.json")) is { } sessionLost)
            lost.Add(sessionLost);
        else
            Progress("The browser's session from before the upgrade still opens the Portal.");

        if (await browser.PasswordRefusedAsync(quickstart) is { } passwordRefused)
            lost.Add(passwordRefused);
        else
            Progress("The administrator still signs in with their password.");

        // ── Data ──

        var holdings = await Holdings.ReadAsync(signedIn);
        Progress($"It holds {string.Join(", ", holdings.Summary())}.");
        lost.AddRange(holdings.LostSince(before.Holdings));

        // ── What it built, and its secrets ──

        Progress("Waiting for the placements to stand as they stood…");
        lost.AddRange(await StandingKeptAsync(signedIn, before.Standing, TimeSpan.FromMinutes(15)));

        Progress("Checking every credential and execution target again…");
        var checks = await CheckAllAsync(signedIn);

        foreach (var (subject, was) in before.Checks)
        {
            var @is = checks.GetValueOrDefault(subject, "gone");

            if (@is != was)
                lost.Add($"{subject}'s check answered {@is}, where before the upgrade it answered {was}.");
        }

        if (lost.Count > 0)
            Assert.Fail($"The upgrade lost or broke {lost.Count}:\n- {string.Join("\n- ", lost)}");

        Progress("Nothing was lost.");
    }

    /// <summary>What the first check records for the second.</summary>
    private sealed record Before(
        int Revision,
        Holdings Holdings,
        Dictionary<string, Placement> Standing,
        Dictionary<string, string> Checks,
        string RefreshToken);

    /// <summary>
    /// A placement, named as a person finds it, and how it stands: with its work's status while work holds it, so that
    /// work held for an approval before the upgrade must still be held after it.
    /// </summary>
    private sealed record Placement(string Name, string Status, string EnvironmentId, string? Work);

    private void Progress(string message) => TestContext.WriteLine($"{DateTime.Now:HH:mm:ss} {message}");

    private static async Task<(Quickstart Quickstart, string State)> LabAsync()
    {
        var state = Environment.GetEnvironmentVariable("UPGRADE_STATE");

        if (string.IsNullOrEmpty(state))
            Assert.Inconclusive("UPGRADE_STATE is not set. aspire/Lembos.Deploy.Upgrade/run.sh runs the upgrade test.");

        var (quickstart, missing) = await Quickstart.FindAsync();

        if (quickstart is null)
            Assert.Inconclusive(missing ?? "The lab is not up.");

        Directory.CreateDirectory(state);
        return (quickstart, state);
    }

    // ── Placements ──

    /// <summary>
    /// Every placement: each environment's foundation and slots, which the sample builds, and each component's and
    /// resource's, which an installation in use has too.
    /// </summary>
    private static async Task<Dictionary<string, Placement>> PlacementsAsync(Platform platform)
    {
        var placements = new Dictionary<string, Placement>();

        foreach (var environment in await platform.ListAsync("environments", EnvironmentPlacements))
        {
            var name = environment.GetProperty("qualifiedName").GetString();
            var id = environment.GetProperty("id").GetString()!;

            if (environment.GetProperty("foundation") is { ValueKind: JsonValueKind.Object } foundation)
                placements[foundation.GetProperty("id").GetString()!] = OfEnvironment($"the foundation of {name}", foundation, id);

            foreach (var slot in environment.GetProperty("instances").EnumerateArray())
            {
                placements[slot.GetProperty("id").GetString()!] =
                    OfEnvironment($"the slot {name}/{slot.GetProperty("slotName").GetString()}", slot, id);
            }
        }

        foreach (var node in await platform.ListAsync("workloadInstances", WorkloadPlacements))
        {
            var environment = node.GetProperty("environment") is { ValueKind: JsonValueKind.Object } found
                ? found.GetProperty("qualifiedName").GetString()
                : "an environment that is gone";
            var standing = node.GetProperty("standing");
            var status = standing.GetProperty("status").GetString()!;
            // Work the summary does not show is still work.
            var work = !Busy.Contains(status) ? null
                : standing.GetProperty("work") is { ValueKind: JsonValueKind.Object } held ? held.GetProperty("status").GetString()
                : "RUNNING";

            placements[node.GetProperty("id").GetString()!] = new Placement(
                $"the {node.GetProperty("subjectType").GetString()!.ToLowerInvariant()} in {environment}/{node.GetProperty("slotName").GetString()}",
                Described(status, work, node.GetProperty("hasDrifted").GetBoolean() ? "drifted" : null),
                node.GetProperty("environmentId").GetString()!,
                work);
        }

        return placements;
    }

    private static Placement OfEnvironment(string name, JsonElement instance, string environmentId)
    {
        var latest = instance.GetProperty("latestGroupExecution");
        var work = latest.ValueKind == JsonValueKind.Object && latest.GetProperty("status").GetString() is { } status
                   && Unfinished.Contains(status)
            ? status
            : null;

        return new Placement(
            name,
            Described(instance.GetProperty("lifecycle").GetString()!, work, instance.GetProperty("isOutOfDate").GetBoolean() ? "out of date" : null),
            environmentId,
            work);
    }

    private static string Described(string status, string? work, string? otherwise) =>
        work is not null ? $"{status}, its work {work}"
        : otherwise is not null ? $"{status}, {otherwise}"
        : status;

    /// <summary>
    /// The placements once no work has held any of them for a minute, except work that waits for a person: a build the
    /// sample's production guard holds for an approval, and the placements of its environment queued behind it.
    /// </summary>
    private async Task<Dictionary<string, Placement>> SettledAsync(Platform platform, TimeSpan limit)
    {
        var deadline = DateTime.UtcNow + limit;
        var calm = 0;
        var said = "";

        while (true)
        {
            var placements = await PlacementsAsync(platform);
            var counts = Count(placements);

            if (counts != said)
                Progress($"   {counts}");

            said = counts;
            var approving = placements.Values.Where(placement => placement.Work == "WAITING")
                .Select(placement => placement.EnvironmentId).ToHashSet();
            var working = placements.Values.Any(placement =>
                placement.Work is not null
                && !(approving.Contains(placement.EnvironmentId) && placement.Work is "WAITING" or "PENDING"));
            calm = placements.Count == 0 || working ? 0 : calm + 1;

            if (calm >= 3)
                return placements;

            if (DateTime.UtcNow > deadline)
                Assert.Fail($"The placements were still being built after {limit.TotalMinutes} minutes: {counts}");

            await Task.Delay(TimeSpan.FromSeconds(20));
        }
    }

    /// <summary>Each placement that does not stand as it stood before, once it has had <paramref name="limit"/> to.</summary>
    private async Task<IReadOnlyList<string>> StandingKeptAsync(
        Platform platform, Dictionary<string, Placement> before, TimeSpan limit)
    {
        var deadline = DateTime.UtcNow + limit;
        var said = "";

        while (true)
        {
            var now = await PlacementsAsync(platform);
            var differ = before
                .Where(was => !now.TryGetValue(was.Key, out var @is) || @is.Status != was.Value.Status)
                .Select(was => now.TryGetValue(was.Key, out var @is)
                    ? $"{was.Value.Name} stands {@is.Status}, where before the upgrade it stood {was.Value.Status}."
                    : $"{was.Value.Name} is gone; before the upgrade it stood {was.Value.Status}.")
                .ToList();

            if (differ.Count == 0 || DateTime.UtcNow > deadline)
                return differ;

            var counts = Count(now);

            if (counts != said)
                Progress($"   {counts}");

            said = counts;
            await Task.Delay(TimeSpan.FromSeconds(20));
        }
    }

    private static string Count(Dictionary<string, Placement> placements) =>
        placements.Count == 0
            ? "no placements yet"
            : string.Join(", ", placements.Values.GroupBy(placement => placement.Status).OrderBy(group => group.Key)
                .Select(group => $"{group.Count()} {group.Key}"));

    // ── Checks ──

    /// <summary>
    /// Asks for every credential's and execution target's check at once, and returns what each answered. A check reads
    /// the secret it holds, so one that answers as it did before shows the secret was kept readable.
    /// </summary>
    private async Task<Dictionary<string, string>> CheckAllAsync(Platform platform)
    {
        var subjects = new List<Checked>();

        foreach (var credential in await platform.ListAsync("credentials", "id qualifiedName canBeChecked"))
        {
            if (credential.GetProperty("canBeChecked").GetBoolean())
            {
                subjects.Add(new Checked(
                    $"The credential {credential.GetProperty("qualifiedName").GetString()}",
                    credential.GetProperty("id").GetString()!,
                    "requestCredentialCheck",
                    "credential(id: $id) { identityCheck { verificationStatus verifiedAt } }",
                    data => data.GetProperty("credential").GetProperty("identityCheck")));
            }
        }

        foreach (var target in await platform.ListAsync("executionTargets", "id qualifiedName"))
        {
            subjects.Add(new Checked(
                $"The execution target {target.GetProperty("qualifiedName").GetString()}",
                target.GetProperty("id").GetString()!,
                "requestExecutionTargetCheck",
                "executionTarget(id: $id) { verificationStatus verifiedAt }",
                data => data.GetProperty("executionTarget")));
        }

        var answers = new Dictionary<string, string>();
        var pending = new Dictionary<Checked, string?>();

        foreach (var subject in subjects)
        {
            var previous = await subject.ReadAsync(platform);

            try
            {
                await platform.MutateAsync(subject.Mutation,
                    $"mutation Check($id: UUID!) {{ {subject.Mutation}(input: {{ id: $id }}) {{ errors {{ ... on Error {{ message }} }} }} }}",
                    new { id = subject.Id });
                pending[subject] = previous.VerifiedAt;
            }
            catch (InvalidOperationException refused)
            {
                Progress($"   {subject.Name}: {refused.Message}");
                answers[subject.Name] = "refused";
            }
        }

        var deadline = DateTime.UtcNow + TimeSpan.FromMinutes(4);

        while (pending.Count > 0 && DateTime.UtcNow < deadline)
        {
            await Task.Delay(TimeSpan.FromSeconds(5));

            foreach (var (subject, verifiedAt) in pending.ToList())
            {
                var reading = await subject.ReadAsync(platform);

                if (reading.VerifiedAt is not null && reading.VerifiedAt != verifiedAt)
                {
                    answers[subject.Name] = reading.Status;
                    pending.Remove(subject);
                }
            }
        }

        foreach (var subject in pending.Keys)
            answers[subject.Name] = "no answer within 4 minutes";

        foreach (var (name, answer) in answers.OrderBy(answer => answer.Key))
            Progress($"   {name}: {answer}");

        return answers;
    }

    private sealed record Checked(
        string Name, string Id, string Mutation, string Selection, Func<JsonElement, JsonElement> Reading)
    {
        public async Task<(string Status, string? VerifiedAt)> ReadAsync(Platform platform)
        {
            var reading = Reading(await platform.QueryAsync($"query Read($id: UUID!) {{ {Selection} }}", new { id = Id }));
            var verifiedAt = reading.GetProperty("verifiedAt");

            return (reading.GetProperty("verificationStatus").GetString()!,
                verifiedAt.ValueKind == JsonValueKind.String ? verifiedAt.GetString() : null);
        }
    }

    // ── The cluster ──

    /// <summary>The chart's Helm release: its newest revision, and that revision's status.</summary>
    private static async Task<(int Revision, string Status)> HelmReleaseAsync(Quickstart quickstart)
    {
        var secrets = await quickstart.Cluster.CoreV1.ListNamespacedSecretAsync(Namespace, labelSelector: "owner=helm");
        var newest = secrets.Items
            .Select(secret => (Revision: int.Parse(secret.Metadata.Labels["version"]), Status: secret.Metadata.Labels["status"]))
            .OrderByDescending(release => release.Revision)
            .FirstOrDefault();

        if (newest == default)
            Assert.Fail($"The namespace {Namespace} has no Helm release.");

        return newest;
    }

    private async Task LogImagesAsync(Quickstart quickstart)
    {
        var deployments = await quickstart.Cluster.AppsV1.ListNamespacedDeploymentAsync(Namespace);

        foreach (var deployment in deployments.Items.OrderBy(deployment => deployment.Metadata.Name))
        {
            var images = deployment.Spec.Template.Spec.Containers.Select(container => container.Image);
            Progress($"   {deployment.Metadata.Name}: {string.Join(", ", images)}");
        }
    }

    /// <summary>
    /// The chart's workloads that are not ready once they have had <paramref name="limit"/> to be, each with why: what
    /// its containers last did, and the end of the log of one that stopped.
    /// </summary>
    private static async Task<IReadOnlyList<string>> NotRunningAsync(Quickstart quickstart, TimeSpan limit)
    {
        var cluster = quickstart.Cluster;
        var deadline = DateTime.UtcNow + limit;

        while (true)
        {
            var deployments = (await cluster.AppsV1.ListNamespacedDeploymentAsync(Namespace)).Items
                .Where(deployment => (deployment.Status.ReadyReplicas ?? 0) < (deployment.Spec.Replicas ?? 1))
                .Select(deployment => deployment.Metadata.Name);
            var statefulSets = (await cluster.AppsV1.ListNamespacedStatefulSetAsync(Namespace)).Items
                .Where(set => (set.Status.ReadyReplicas ?? 0) < (set.Spec.Replicas ?? 1))
                .Select(set => set.Metadata.Name);
            var notReady = deployments.Concat(statefulSets).ToList();

            if (notReady.Count == 0)
                return [];

            if (DateTime.UtcNow > deadline)
            {
                var pods = (await cluster.CoreV1.ListNamespacedPodAsync(Namespace)).Items;
                var why = new List<string>();

                foreach (var workload in notReady)
                {
                    var said = new StringBuilder($"{workload} is not ready.");

                    foreach (var pod in pods.Where(pod => pod.Metadata.Name.StartsWith(workload + "-", StringComparison.Ordinal)))
                    {
                        foreach (var container in pod.Status.ContainerStatuses ?? [])
                        {
                            if (container.Ready)
                                continue;

                            var waiting = container.State.Waiting?.Reason;
                            var stopped = container.LastState.Terminated;
                            said.Append($" {pod.Metadata.Name}/{container.Name}: {waiting ?? "not ready"}");

                            if (stopped is null)
                                continue;

                            said.Append($", last stopped {stopped.Reason} with exit code {stopped.ExitCode}. Its log ended:");
                            await using var log = await cluster.CoreV1.ReadNamespacedPodLogAsync(
                                pod.Metadata.Name, Namespace, container: container.Name, previous: true, tailLines: 15);
                            using var reader = new StreamReader(log);
                            said.Append('\n').Append(await reader.ReadToEndAsync());
                        }
                    }

                    why.Add(said.ToString());
                }

                return why;
            }

            await Task.Delay(TimeSpan.FromSeconds(10));
        }
    }
}
