using System.Text.Json;
using System.Xml.Linq;
using Readme.Core.Formats;

namespace Readme.Core.Tests;

/// <summary>
/// Ported from FormatManifestTests.swift: the registry, the Windows package and the installer all say
/// what <c>Readme/Formats/formats.json</c> says. The Mac's own associations and the web adapter are
/// checked there.
/// </summary>
[TestClass]
public sealed class FormatManifestTests
{
    sealed record MagicEntry(int Offset, string Bytes, int? Within);

    sealed record FormatEntry(string Id, string Name, List<string> Extensions, List<string> MimeTypes, string UtType,
        string HandlerRank, List<MagicEntry> Magic, string StoredExtension, string BundleEntry, string Layout);

    sealed record ManifestFile(List<FormatEntry> Formats);

    static string ManifestPath(string name) => Path.Combine(AppContext.BaseDirectory, "Manifest", name);

    static List<FormatEntry> Manifest() =>
        JsonSerializer.Deserialize<ManifestFile>(File.ReadAllText(ManifestPath("formats.json")),
            new JsonSerializerOptions { PropertyNameCaseInsensitive = true })!.Formats;

    static IEnumerable<string> Differences(IBookFormat format, FormatEntry entry)
    {
        static string Hex(byte[] bytes) => Convert.ToHexString(bytes).ToLowerInvariant();
        var pairs = new (string Field, string Native, string Listed)[]
        {
            ("id", format.Id, entry.Id),
            ("name", format.Name, entry.Name),
            ("extensions", string.Join(",", format.Extensions), string.Join(",", entry.Extensions)),
            ("mimeTypes", string.Join(",", format.MimeTypes), string.Join(",", entry.MimeTypes)),
            ("utType", format.UtType, entry.UtType),
            ("handlerRank", format.HandlerRank.ToString().ToLowerInvariant(), entry.HandlerRank),
            ("magic", string.Join(",", format.Magic.Select(m => $"{m.Offset}+{m.Within}:{Hex(m.Bytes)}")),
                string.Join(",", entry.Magic.Select(m => $"{m.Offset}+{m.Within ?? 0}:{m.Bytes.ToLowerInvariant()}"))),
            ("storedExtension", format.StoredExtension, entry.StoredExtension),
            ("bundleEntry", format.BundleEntry, entry.BundleEntry),
            ("layout", format.Layout.ToString().ToLowerInvariant(), entry.Layout),
        };
        return pairs.Where(p => p.Native != p.Listed).Select(p => $"{entry.Id}.{p.Field}: {p.Native} vs {p.Listed}");
    }

    [TestMethod]
    public void TheRegistryIsTheManifest()
    {
        var manifest = Manifest();
        CollectionAssert.AreEqual(manifest.Select(e => e.Id).ToList(), BookFormats.Standard.All.Select(f => f.Id).ToList());
        foreach (var (format, entry) in BookFormats.Standard.All.Zip(manifest))
            Assert.AreEqual("", string.Join("; ", Differences(format, entry)));
    }

    /// <summary>The package: a file type association per format, each extension with its MIME type.</summary>
    [TestMethod]
    public void ThePackageOpensWhatTheManifestLists()
    {
        var manifest = Manifest();
        var xml = XDocument.Load(ManifestPath("Package.appxmanifest"));
        var associations = xml.Descendants().Where(e => e.Name.LocalName == "FileTypeAssociation"
            && (string?)e.Attribute("Name") != "readmelibrary");
        var types = new Dictionary<string, string?>();
        var names = new Dictionary<string, string?>();
        foreach (var association in associations)
        {
            var name = association.Elements().FirstOrDefault(e => e.Name.LocalName == "DisplayName")?.Value;
            foreach (var fileType in association.Descendants().Where(e => e.Name.LocalName == "FileType"))
            {
                var ext = fileType.Value.TrimStart('.');
                types[ext] = (string?)fileType.Attribute("ContentType");
                names[ext] = name;
            }
        }
        CollectionAssert.AreEquivalent(manifest.SelectMany(e => e.Extensions).ToList(), types.Keys.ToList());
        foreach (var entry in manifest)
            foreach (var ext in entry.Extensions)
            {
                Assert.AreEqual(entry.MimeTypes[0], types[ext], ext);
                Assert.AreEqual(entry.Name, names[ext], ext);
            }
    }

    /// <summary>The installer: each extension in Open With, Default apps and the app's capabilities, and never made Readme's outright.</summary>
    [TestMethod]
    public void TheInstallerOffersWhatTheManifestLists()
    {
        var manifest = Manifest();
        var lines = File.ReadAllLines(ManifestPath("Readme.iss")).Where(l => l.StartsWith("Root: HKA;")).ToList();
        bool Has(params string[] parts) => lines.Any(line => parts.All(line.Contains));
        var offered = lines.Where(l => l.Contains("\\OpenWithProgids\""))
            .Select(l => l[(l.IndexOf("Software\\Classes\\.", StringComparison.Ordinal) + "Software\\Classes\\.".Length)..])
            .Select(rest => rest[..rest.IndexOf('\\')])
            .Where(ext => ext != "readmelibrary").ToList();
        CollectionAssert.AreEquivalent(manifest.SelectMany(e => e.Extensions).ToList(), offered);
        foreach (var entry in manifest)
            foreach (var ext in entry.Extensions)
            {
                var progId = $"Readme.{ext}";
                Assert.IsTrue(Has($"Subkey: \"Software\\Classes\\{progId}\";", $"ValueData: \"{entry.Name}\""), ext);
                Assert.IsTrue(Has($"Software\\Classes\\{progId}\\shell\\open\\command"), ext);
                Assert.IsTrue(Has($"Software\\Classes\\.{ext}\\OpenWithProgids", $"ValueName: \"{progId}\""), ext);
                Assert.IsTrue(Has("Readme.exe\\SupportedTypes", $"ValueName: \".{ext}\""), ext);
                Assert.IsTrue(Has("Capabilities\\FileAssociations", $"ValueName: \".{ext}\"", $"ValueData: \"{progId}\""), ext);
                Assert.IsFalse(Has($"Subkey: \"Software\\Classes\\.{ext}\";"), $"{ext} is never taken over");
            }
    }
}
