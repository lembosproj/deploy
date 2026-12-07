namespace Lembos.Deploy.Walkthrough;

/// <summary>
/// The walkthrough lembos.dev documents, end to end, through the Portal of a fresh quickstart.
/// </summary>
/// <remarks>
/// One test, its chapters in order, because each stands on what the one before it built: the environment blueprint
/// first, since everything else is designed against what it promises, then the environment, whose cluster is built
/// while the resource and component blueprints are written; a resource needs its environment, a component its
/// resources. A chapter that fails stops the run there, and
/// the log names it. It refuses a quickstart something has already been built on: the walkthrough creates every name
/// it uses, and a second run would meet the first one's. <c>run.sh --fresh</c> wipes the quickstart first.
/// <para>
/// The screens are written to <c>artifacts/walkthrough</c> at the repository's root, or to <c>WALKTHROUGH_SHOTS</c>,
/// each in light and dark, under the names lembos.dev's pages use.
/// </para>
/// </remarks>
[TestClass]
public sealed partial class Walkthrough
{
    private Quickstart _quickstart = null!;
    private Portal _portal = null!;

    public TestContext TestContext { get; set; } = null!;

    [TestMethod]
    public async Task FromAFreshQuickstart_ACheckoutServiceIsReleased_WiredToTheDatabaseAndCacheItsEnvironmentProvides()
    {
        var (quickstart, missing) = await Quickstart.FindAsync();

        if (quickstart is null)
            Assert.Inconclusive(missing ?? "The quickstart is not up.");

        _quickstart = quickstart;

        var shots = Environment.GetEnvironmentVariable("WALKTHROUGH_SHOTS")
                    ?? Path.Combine(quickstart.AppHostDirectory, "..", "..", "artifacts", "walkthrough");

        await using var portal = await Portal.SignInAsync(quickstart, Path.GetFullPath(shots));
        _portal = portal;
        _portal.Log = Progress;
        Progress($"Signed in to {Quickstart.Portal}. Screens go to {_portal.Shots}");

        await RequireFreshAsync();

        await ChapterAsync("Onboarding: Ada is invited, activates her account, and joins the Checkout Squad", OnboardAsync);
        await ChapterAsync("The execution target: the lab's AWS account, reached as a role in it", RegisterTargetAsync);
        await ChapterAsync("aws/landing-zone: the environment blueprint and what it publishes", LandingZoneAsync);
        await ChapterAsync("northwind/sandbox: an environment on the landing zone, with one slot", EnvironmentAsync);
        await ChapterAsync("aws/redis: a cache that reads the environment", ResourceBlueprintsAsync);
        await ChapterAsync("kubernetes/service: the component blueprint", ServiceAsync);
        await ChapterAsync("checkout: a system, its cache, the component and its build", CatalogAsync);
        await ChapterAsync("The cache's spec: placed in the slot, and provisioned", ResourcesAsync);
        await ChapterAsync("checkout/cart-service: wired to the cache, released, and running", ComponentAsync);

        Progress($"Done in {Portal.Elapsed(_started)}. Screens: {_portal.Shots}");
    }

    private readonly DateTime _started = DateTime.UtcNow;

    private const int Chapters = 9;

    private int _chapter;

    /// <summary>
    /// A line of progress with the time of day, shown as it happens: testconfig.json has MSTest echo the test's output
    /// live, so a run of half an hour says where it is.
    /// </summary>
    private void Progress(string message) => TestContext.WriteLine($"{DateTime.Now:HH:mm:ss} {message}");

    private async Task ChapterAsync(string name, Func<Task> chapter)
    {
        var started = DateTime.UtcNow;
        Progress($"── {++_chapter}/{Chapters} {name}");
        await chapter();
        Progress($"   finished in {Portal.Elapsed(started)}");
    }

    /// <summary>Inconclusive on a quickstart the walkthrough, or anyone, has already built on.</summary>
    private async Task RequireFreshAsync()
    {
        await _portal.GoAsync("/platform/blueprints");

        if (await _portal.Page.Locator("a[href*=\"/platform/blueprints/\"]").CountAsync() > 0)
        {
            Assert.Inconclusive(
                "The quickstart already has blueprints. The walkthrough builds on a fresh one: run "
                + "aspire/Lembos.Deploy.Walkthrough/run.sh --fresh, which wipes it first.");
        }
    }
}
