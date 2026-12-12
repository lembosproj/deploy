using System.Text.Json;

namespace Lembos.Deploy.Upgrade;

/// <summary>
/// What an installation holds, as its API lists it: every entity by its id, with the fields an upgrade must not change.
/// </summary>
/// <remarks>
/// Each list is read with fields that 1.0.0 published and every 1.x release keeps, so the same reading works on the
/// release before the upgrade and on the change after it. A later release may hold more, such as a new built-in role:
/// only what was there before is compared.
/// </remarks>
internal sealed record Holdings(Dictionary<string, Dictionary<string, string>> Lists)
{
    private static readonly (string Field, string Selection)[] Read =
    [
        ("groups", "id name parentGroupId memberCount"),
        ("users", "id email name"),
        ("serviceAccounts", "id name clientId"),
        ("roles", "id name isBuiltIn"),
        ("businessDomains", "id ownerId qualifiedName"),
        ("softwareSystems", "id ownerId qualifiedName"),
        ("apis", "id ownerId qualifiedName lifecycle latestPublishedVersionTag"),
        ("components", "id ownerId qualifiedName lifecycle"),
        ("resources", "id ownerId qualifiedName"),
        ("blueprints", "id ownerId qualifiedName versions { id versionTag status }"),
        ("environments", "id ownerId qualifiedName stage versions { id versionTag status }"),
        ("credentials", "id ownerId qualifiedName type"),
        ("executionTargets", "id ownerId qualifiedName provider"),
        ("policies", "id ownerId qualifiedName"),
        ("placementRules", "id ownerId name"),
        ("artifacts", "id ownerId coordinate digest"),
        ("workloadInstances", "id type subjectType slotName environmentId"),
        ("auditLog", "id eventName entityName")
    ];

    public static async Task<Holdings> ReadAsync(Platform platform)
    {
        var lists = new Dictionary<string, Dictionary<string, string>>();

        foreach (var (field, selection) in Read)
        {
            var nodes = await platform.ListAsync(field, selection);
            lists[field] = nodes.ToDictionary(node => node.GetProperty("id").GetString()!, node => node.GetRawText());
        }

        return new Holdings(lists);
    }

    /// <summary>One line per list, with its count, for the log.</summary>
    public IEnumerable<string> Summary() => Lists.Select(list => $"{list.Key}: {list.Value.Count}");

    /// <summary>What <paramref name="before"/> held that this does not, or holds differently: one line for each.</summary>
    public IReadOnlyList<string> LostSince(Holdings before)
    {
        var lost = new List<string>();

        foreach (var (field, entities) in before.Lists)
        {
            var now = Lists.GetValueOrDefault(field) ?? [];

            foreach (var (id, was) in entities)
            {
                if (!now.TryGetValue(id, out var @is))
                    lost.Add($"{field}: {NameOf(was)} is gone");
                else if (@is != was)
                    lost.Add($"{field}: {NameOf(was)} changed from {was} to {@is}");
            }
        }

        return lost;
    }

    /// <summary>A name a person finds the entity by, from what was read of it.</summary>
    private static string NameOf(string read)
    {
        var node = JsonDocument.Parse(read).RootElement;

        foreach (var name in new[] { "qualifiedName", "name", "email", "coordinate", "entityName" })
        {
            if (node.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String)
                return $"{value.GetString()} ({node.GetProperty("id").GetString()})";
        }

        return node.GetProperty("id").GetString()!;
    }
}
