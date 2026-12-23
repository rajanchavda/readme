using Readme.Core.Reader;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.Pickers;
using Windows.Storage.Streams;

namespace Readme.App;

/// <summary>A quote picture on its way out of the app (QuoteExport.swift). Only ever to where the reader sends it.</summary>
static class QuoteExport
{
    /// <summary>Holds the files handed to the share menu.</summary>
    static string Folder => Path.Combine(Path.GetTempPath(), "Readme", "QuotePictures");

    public static async Task CopyAsync(byte[] png)
    {
        // Not disposed: the clipboard reads it, and Flush has it kept after the app closes.
        var stream = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
        {
            writer.WriteBytes(png);
            await writer.StoreAsync();
        }
        var data = new DataPackage { RequestedOperation = DataPackageOperation.Copy };
        data.SetBitmap(RandomAccessStreamReference.CreateFromStream(stream));
        Clipboard.SetContent(data);
        Clipboard.Flush();
    }

    /// <summary>Asks where, and writes it there. False if the reader cancels.</summary>
    public static async Task<bool> SaveAsync(byte[] png, string title, nint hwnd)
    {
        var picker = new FileSavePicker
        {
            SuggestedStartLocation = PickerLocationId.PicturesLibrary,
            SuggestedFileName = Path.GetFileNameWithoutExtension(QuotePicture.FileName(title)),
        };
        picker.FileTypeChoices.Add("PNG picture", [".png"]);
        WinRT.Interop.InitializeWithWindow.Initialize(picker, hwnd);
        if (await picker.PickSaveFileAsync() is not { } file) return false;
        await File.WriteAllBytesAsync(file.Path, png);
        return true;
    }

    /// <summary>Opens the system's share menu over the window with the picture as a file, named for its book.</summary>
    public static async Task ShareAsync(byte[] png, string title, nint hwnd)
    {
        Directory.CreateDirectory(Folder);
        var path = Path.Combine(Folder, QuotePicture.FileName(title));
        await File.WriteAllBytesAsync(path, png);
        var file = await StorageFile.GetFileFromPathAsync(path);
        var manager = DataTransferManagerInterop.GetForWindow(hwnd);
        void Fill(DataTransferManager sender, DataRequestedEventArgs e)
        {
            sender.DataRequested -= Fill;
            e.Request.Data.Properties.Title = title;
            e.Request.Data.SetStorageItems([file]);
        }
        manager.DataRequested += Fill;
        try { DataTransferManagerInterop.ShowShareUIForWindow(hwnd); }
        catch
        {
            manager.DataRequested -= Fill;
            throw;
        }
    }

    /// <summary>What was shared last time isn't needed again. One still being read is left for next time.</summary>
    public static void EmptyFolder()
    {
        try { if (Directory.Exists(Folder)) Directory.Delete(Folder, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}
