using System.Text;
using Readme.Core.Zip;

namespace Readme.Core.Tests;

/// <summary>Ported from ZipWriterTests.swift.</summary>
[TestClass]
public sealed class ZipWriterTests
{
    [TestMethod]
    public void CrcOfTheStandardCheckString()
    {
        Assert.AreEqual(0xCBF4_3926u, Crc32.Checksum("123456789"u8));
        Assert.AreEqual(0u, Crc32.Checksum([]));
    }

    [TestMethod]
    public void RoundTripsThroughZipReader()
    {
        using var folder = new TempFolder();
        var path = folder["out.zip"];
        var book = Fixtures.Of("long.epub");
        using (var writer = new ZipWriter(path))
        {
            writer.Add("a.json", """{"k":1}"""u8);
            writer.Add("books/x/book.epub", book);
            writer.Finish();
        }
        var archive = ZipReader.Open(path);
        Assert.IsNotNull(archive);
        CollectionAssert.AreEquivalent(new[] { "a.json", "books/x/book.epub" }, archive.Names.ToArray());
        CollectionAssert.AreEqual("""{"k":1}"""u8.ToArray(), archive.Data("a.json", 1 << 20));
        CollectionAssert.AreEqual(File.ReadAllBytes(book), archive.Data("books/x/book.epub", 1 << 30));
    }

    [TestMethod]
    public void SystemZipReadsWhatItWrites()
    {
        // A second opinion that the layout is a valid zip, from .NET's own reader.
        using var folder = new TempFolder();
        var path = folder["out.zip"];
        using (var writer = new ZipWriter(path))
        {
            writer.Add("manifest.json", "{}"u8);
            writer.Finish();
        }
        using var zip = System.IO.Compression.ZipFile.OpenRead(path);
        Assert.AreEqual("manifest.json", zip.Entries.Single().FullName);
    }

    [TestMethod]
    public void OverwritesAnExistingFile()
    {
        using var folder = new TempFolder();
        var path = folder["out.zip"];
        File.WriteAllBytes(path, Enumerable.Repeat((byte)0xFF, 1 << 20).ToArray());
        using (var writer = new ZipWriter(path))
        {
            writer.Add("a.json", "{}"u8);
            writer.Finish();
        }
        Assert.IsTrue(new FileInfo(path).Length < 1024);
        Assert.IsNotNull(ZipReader.Open(path));
    }

    [TestMethod]
    public void TooLargeFailsAndLeavesNoFile()
    {
        using var folder = new TempFolder();
        var path = folder["out.zip"];
        var writer = new ZipWriter(path, limit: 100);
        var error = Assert.ThrowsExactly<ZipWriterException>(() => writer.Add("big", new byte[200]));
        Assert.AreEqual(ZipWriterFailure.TooLarge, error.Failure);
        Assert.IsFalse(File.Exists(path));
    }

    [TestMethod]
    public void AbandonedWriterLeavesNoFile()
    {
        using var folder = new TempFolder();
        var path = folder["out.zip"];
        using (var writer = new ZipWriter(path)) writer.Add("a.json", "{}"u8);
        Assert.IsFalse(File.Exists(path));
    }
}
