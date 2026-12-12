// Use Windows' own codecs for the two WMA sound files in the original game.
using System;
using System.IO;
using Windows.Storage;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;

static class Audio {
    public static int Main(string[] paths) {
        try {
            var source = StorageFile.GetFileFromPathAsync(paths[0]).AsTask().Result;
            var folder = StorageFolder.GetFolderFromPathAsync(Path.GetDirectoryName(paths[1])).AsTask().Result;
            var dest = folder.CreateFileAsync(Path.GetFileName(paths[1]), CreationCollisionOption.FailIfExists).AsTask().Result;
            var profile = MediaEncodingProfile.CreateWav(AudioEncodingQuality.High);
            var job = new MediaTranscoder().PrepareFileTranscodeAsync(source, dest, profile).AsTask().Result;
            if (!job.CanTranscode) throw new IOException(job.FailureReason.ToString());
            job.TranscodeAsync().AsTask().Wait();
            return 0;
        } catch (Exception e) {
            Console.Error.WriteLine(e.GetBaseException().Message);
            return 1;
        }
    }
}
