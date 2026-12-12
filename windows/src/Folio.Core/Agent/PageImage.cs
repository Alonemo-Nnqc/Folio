using System.Text.Json.Nodes;
using SkiaSharp;

namespace Folio.Core.Agent;

/// <summary>The picture in a tool's result (view_page): kept small, because a few megabytes of it fill an agent's context window.</summary>
public static class PageImage
{
    /// <summary>Where a result carries its picture: {"mime_type", "data"} (base64). MCP sends it as an image, the command line saves it.</summary>
    public const string Key = "page_image";
    public const int LongSide = 1568, MaxBytes = 300_000;

    /// <summary>Draws part of a page (edges from 0 to 1, from the top left) as an encoded image about LongSide pixels long, with the
    /// PDF's page count. The platform's: folio-cli sets it to Windows.Data.Pdf.</summary>
    public static Func<string, int, double, double, double, double, Task<(byte[] Image, int PageCount)>>? Render { get; set; }

    public static (byte[] Data, int Width, int Height) Jpeg(byte[] encoded)
    {
        using var drawn = SKBitmap.Decode(encoded) ?? throw new ToolError("Cannot read the page's image.");
        // Windows draws larger than asked on a scaled display (a 180% screen: 2822 pixels for 1568).
        double shrink = Math.Min(1, LongSide / (double)Math.Max(drawn.Width, drawn.Height));
        using var smaller = shrink < 1
            ? drawn.Resize(new SKImageInfo((int)Math.Round(drawn.Width * shrink), (int)Math.Round(drawn.Height * shrink)), new SKSamplingOptions(SKFilterMode.Linear, SKMipmapMode.Linear))
            : null;
        var bitmap = smaller ?? drawn;
        using var image = SKImage.FromBitmap(bitmap);
        byte[] data = [];
        foreach (int quality in (int[])[85, 70, 55, 40])
        {
            using var jpeg = image.Encode(SKEncodedImageFormat.Jpeg, quality);
            data = jpeg.ToArray();
            if (data.Length <= MaxBytes) break;
        }
        return (data, bitmap.Width, bitmap.Height);
    }

    /// <summary>Takes the picture out of a result (null when it has none).</summary>
    public static (string MimeType, string Data)? Take(JsonNode? result)
    {
        if (result is not JsonObject fields || fields[Key] is not JsonObject image || image["data"].Str() is not { } data) return null;
        fields.Remove(Key);
        return (image["mime_type"].Str() ?? "image/jpeg", data);
    }
}
