namespace Lembos.Deploy.Walkthrough;

/// <summary>
/// The walkthrough lembos.dev documents, end to end, through the Portal of a fresh quickstart.
/// </summary>
/// <remarks>
/// One test, its chapters in order, because each stands on what the one before it built: the environment blueprint
/// first, since everything else is designed against what it promises, then the environment, which builds while the
/// resource and component blueprints are written; a resource needs its environment, a component its resources. A chapter that fails stops the run there, and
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

        await RequireFreshAsync();

        await ChapterAsync("Onboarding: Ada is invited, activates her account, and joins the Checkout Squad", OnboardAsync);
        await ChapterAsync("The execution target: the cluster the quickstart runs in", RegisterTargetAsync);
        await ChapterAsync("platform/cluster-landing-zone: the environment blueprint and what it publishes", LandingZoneAsync);
        await ChapterAsync("northwind/dev: an environment on the landing zone, with one slot", EnvironmentAsync);
        await ChapterAsync("platform/postgres-database and platform/redis-instance: reading the environment", ResourceBlueprintsAsync);
        await ChapterAsync("platform/web-service: the component blueprint", WebServiceAsync);
        await ChapterAsync("checkout: a system, the component, its build and its two resources", CatalogAsync);
        await ChapterAsync("The resources' specs: placed in the slot, and provisioned", ResourcesAsync);
        await ChapterAsync("checkout/cart-service: wired to its resources, released, and running", ComponentAsync);

        TestContext.WriteLine($"Screens: {_portal.Shots}");
    }

    private async Task ChapterAsync(string name, Func<Task> chapter)
    {
        TestContext.WriteLine($"── {name}");
        await chapter();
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
