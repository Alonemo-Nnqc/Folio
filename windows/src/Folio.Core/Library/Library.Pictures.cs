using System.Security.Cryptography;
using System.Text.RegularExpressions;

namespace Folio.Core;

// Port of macos/.../FolioCore/Library/Library+Pictures.swift.

/// <summary>The pictures of notes and documents: in <c>Images/</c> beside <c>Files/</c>, named after what is in them, so that
/// the same one is kept once and a package never brings two under one name. A note names one as a document in <c>Files/</c>
/// would: <c>![](../Images/image-….png)</c>, which other programs find too.</summary>
public sealed partial class Library
{
    public const string PicturesFolder = "Images";
    /// <summary>What can be shown on either system.</summary>
    public static readonly IReadOnlySet<string> PictureTypes = new HashSet<string> { "png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "avif" };

    /// <summary>Keeps a picture; returns its address in a note.</summary>
    public string SavePicture(byte[] data, string type)
    {
        type = type.ToLowerInvariant();
        if (!PictureTypes.Contains(type)) throw new ArgumentException("not a picture", nameof(type));
        var name = $"image-{Convert.ToHexStringLower(SHA256.HashData(data).AsSpan(0, 6))}.{type}";
        var path = Path.Combine(Store.Root, PicturesFolder, name);
        if (!System.IO.File.Exists(path))
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var partial = path + ".partial";
            System.IO.File.WriteAllBytes(partial, data);
            System.IO.File.Move(partial, path, overwrite: true);
        }
        return $"../{PicturesFolder}/{name}";
    }

    [GeneratedRegex(@"\bImages/image-[0-9a-f]{12}\.[a-z0-9]{2,5}\b")] private static partial Regex Picture();

    /// <summary>The pictures kept here that a text names, as paths in the library.</summary>
    static IEnumerable<string> PicturesNamedIn(string text) => text.Contains("Images/image-") ? Picture().Matches(text).Select(m => m.Value) : [];
}
