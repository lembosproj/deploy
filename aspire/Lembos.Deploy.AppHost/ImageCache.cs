/// <summary>
/// A pull-through cache for each registry the lab's clusters pull from, kept across lab resets, so an image crosses the
/// network once rather than on every fresh start.
/// </summary>
/// <remarks>
/// A fresh start makes every cluster anew, and each new cluster pulls every image again: the chart's, the add-ons' and
/// the sample's. On a slow network that is most of a start, and an image slower than its Helm wait fails the install.
/// <para>
/// Floci has no setting for a cluster's registry mirrors; it writes k3s's own <c>registries.yaml</c> for its ECR alone.
/// But k3s's containerd reads a <c>hosts.toml</c> for each registry from <c>certs.d</c> on every pull, so a file
/// written into a running cluster takes effect at once. <c>image-cache/mirror-clusters.sh</c> writes one into each
/// cluster Floci starts, the platform's and the ones the sample builds. A cache that does not answer is passed over:
/// containerd then pulls from the registry itself.
/// </para>
/// <para>
/// The caches run on the lab's Docker network, where the clusters reach them by name. Their volumes are not among
/// what <c>scripts/lab-reset.sh</c> removes; <c>docker volume rm</c> on a <c>lembos-deploy-images-*</c> volume empties
/// one.
/// </para>
/// </remarks>
internal static class ImageCache
{
    /// <summary>Each registry, the address its images are fetched from, and the cache's resource name.</summary>
    private static readonly (string Registry, string Upstream, string Name)[] Registries =
    [
        ("ghcr.io", "https://ghcr.io", "image-cache-ghcr"),
        ("quay.io", "https://quay.io", "image-cache-quay"),
        ("registry.k8s.io", "https://registry.k8s.io", "image-cache-k8s"),
        // Last: mirror-clusters.sh takes its hosts.toml to mean a cluster is done.
        ("docker.io", "https://registry-1.docker.io", "image-cache-docker")
    ];

    public static void AddImageCaches(this IDistributedApplicationBuilder builder)
    {
        foreach (var (_, upstream, name) in Registries)
        {
            builder.AddContainer(name, "registry", "3.1.4")
                .WithLifetime(ContainerLifetime.Persistent)
                .WithVolume($"lembos-deploy-images-{name["image-cache-".Length..]}", "/var/lib/registry")
                .WithEnvironment("REGISTRY_PROXY_REMOTEURL", upstream)
                // A month rather than the default week: a lab is often left for longer than that between starts. The
                // registry removes what has expired only where deleting is turned on.
                .WithEnvironment("REGISTRY_PROXY_TTL", "720h")
                .WithEnvironment("REGISTRY_STORAGE_DELETE_ENABLED", "true");
        }

        builder.AddContainer("image-cache-clusters", "docker", "29.10.2-cli")
            // Handed to Docker as it is: the socket is at this path where Docker runs, which on a Mac is a VM, not this
            // machine, and Aspire checks a bind mount's source here.
            .WithContainerRuntimeArgs("--volume", "/var/run/docker.sock:/var/run/docker.sock")
            .WithBindMount(Path.Combine(builder.AppHostDirectory, "image-cache"), "/image-cache", isReadOnly: true)
            .WithEnvironment("IMAGE_CACHES", string.Join(' ', Registries.Select(cache => $"{cache.Registry}={cache.Upstream}={cache.Name}")))
            .WithEntrypoint("sh")
            .WithArgs("/image-cache/mirror-clusters.sh");
    }
}
