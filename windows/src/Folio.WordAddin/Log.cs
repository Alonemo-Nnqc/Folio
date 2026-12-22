using System;
using System.IO;
using System.Text;

namespace Folio.WordAddin
{
    /// <summary>A small log next to Folio's settings; Word hides add-in exceptions otherwise.</summary>
    internal static class Log
    {
        static readonly object Gate = new object();
        static readonly string Path = System.IO.Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Folio", "word-addin.log");

        public static void Write(object message)
        {
            try
            {
                lock (Gate)
                {
                    Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path));
                    if (File.Exists(Path) && new FileInfo(Path).Length > 2 * 1024 * 1024) File.Delete(Path);
                    File.AppendAllText(Path, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + "  " + message + Environment.NewLine, Encoding.UTF8);
                }
            }
            catch { }
        }
    }

    internal static class Json
    {
        public static byte[] Serialize(object value)
        {
            var serializer = new System.Runtime.Serialization.Json.DataContractJsonSerializer(value.GetType());
            using (var stream = new MemoryStream())
            {
                serializer.WriteObject(stream, value);
                return stream.ToArray();
            }
        }

        public static T Deserialize<T>(byte[] data) where T : class
        {
            if (data == null || data.Length == 0) return null;
            try
            {
                var serializer = new System.Runtime.Serialization.Json.DataContractJsonSerializer(typeof(T));
                using (var stream = new MemoryStream(data))
                    return serializer.ReadObject(stream) as T;
            }
            catch (Exception e)
            {
                Log.Write("JSON: " + e.Message);
                return null;
            }
        }
    }
}
