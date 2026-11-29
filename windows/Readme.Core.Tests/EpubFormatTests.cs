using System.Text;
using Readme.Core.Formats;
using Readme.Core.Zip;

namespace Readme.Core.Tests;

/// <summary>Ported from EPUBFormatTests.swift, plus every fixture's verdict.</summary>
[TestClass]
public sealed class EpubFormatTests
{
    [TestMethod]
    [DataRow("drm-bad-xml.epub")]   // encryption.xml that does not parse
    [DataRow("drm-bad-size.epub")]  // declares a size it does not inflate to
    [DataRow("drm-bomb.epub")]      // declares nearly 4 GB
    [DataRow("drm-past-end.epub")]  // declares bytes beyond the end of the file
    [DataRow("drm-rights.epub")]    // Adobe ADEPT
    [DataRow("drm-lcp.epub")]       // Readium LCP
    [DataRow("drm-sinf.epub")]      // Apple FairPlay
    [DataRow("drm.epub")]           // real encryption in encryption.xml
    public void ProtectedInTheseWays(string name) =>
        Assert.AreEqual(ImportError.CopyProtected, Verdict(name));

    [TestMethod]
    [DataRow("not-an-epub.epub")]
    [DataRow("plain-zip.epub")]
    public void NotAnEpub(string name) => Assert.AreEqual(ImportError.NotAnEpub, Verdict(name));

    [TestMethod]
    public void ACommentThatLooksLikeAnEndRecordIsNotOne() => Assert.IsNull(Verdict("pk-comment.epub"));

    [TestMethod]
    public void FontObfuscationAndPlainBooksPass()
    {
        Assert.IsNull(Verdict("obfuscated.epub"));
        Assert.IsNull(Verdict("long.epub"));
    }

    /// <summary>Every fixture is either an EPUB or refused, never an exception of another kind.</summary>
    [TestMethod]
    public void EveryFixtureGetsAVerdict()
    {
        var protectedOrJunk = new[]
        {
            "drm-bad-xml.epub", "drm-bad-size.epub", "drm-bomb.epub", "drm-past-end.epub", "drm-rights.epub",
            "drm-lcp.epub", "drm-sinf.epub", "drm.epub", "not-an-epub.epub", "plain-zip.epub",
        };
        var all = Directory.GetFiles(Fixtures.Root, "*.epub").Select(Path.GetFileName).ToList();
        Assert.AreEqual(24, all.Count);
        foreach (var name in all)
            Assert.AreEqual(protectedOrJunk.Contains(name), Verdict(name!) != null, name);
    }

    [TestMethod]
    public void AMissingFileIsUnreadable() =>
        Assert.AreEqual(ImportError.Unreadable, Verdict("no-such-file.epub"));

    [TestMethod]
    public void EncryptionWithADoctypeIsReadWithoutExpandingEntities()
    {
        var xml = """
            <?xml version="1.0"?>
            <!DOCTYPE encryption [<!ENTITY big "x">]>
            <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
              <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/></enc:EncryptedData>
            </encryption>
            """;
        CollectionAssert.AreEquivalent(new[] { "http://www.idpf.org/2008/embedding" },
            EpubFormat.EncryptionMethods(Encoding.UTF8.GetBytes(xml))!.ToArray());
        Assert.IsNull(EpubFormat.EncryptionMethods(Encoding.UTF8.GetBytes("<encryption><unclosed")));
    }

    static ImportError? Verdict(string name)
    {
        try
        {
            new EpubFormat().Inspect(Fixtures.Of(name));
            return null;
        }
        catch (ImportException error)
        {
            return error.Error;
        }
    }
}
