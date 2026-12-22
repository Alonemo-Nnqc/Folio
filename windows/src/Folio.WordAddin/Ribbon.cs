using System.IO;

namespace Folio.WordAddin
{
    internal static class Ribbon
    {
        public static readonly string Xml = LoadXml();

        static string LoadXml()
        {
            using (var stream = typeof(Ribbon).Assembly.GetManifestResourceStream("Folio.WordAddin.Ribbon.xml"))
            {
                if (stream == null) return "";
                using (var reader = new StreamReader(stream)) return reader.ReadToEnd();
            }
        }
    }
}
