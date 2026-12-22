using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Windows.Forms;

namespace Folio.WordAddin
{
    /// <summary>
    /// Ribbon images drawn with GDI+ (no binary assets to ship) and handed to Office as IPictureDisp.
    /// The palette follows the Folio app icon: navy, cream, orange, plus blue for refresh.
    /// </summary>
    internal static class RibbonIcons
    {
        static readonly Color Navy = Color.FromArgb(0x34, 0x3B, 0x48);
        static readonly Color Orange = Color.FromArgb(0xEE, 0x6C, 0x3C);
        static readonly Color Cream = Color.FromArgb(0xF7, 0xF2, 0xE7);
        static readonly Color Blue = Color.FromArgb(0x0A, 0x84, 0xFF);
        static readonly Color Slate = Color.FromArgb(0x78, 0x82, 0x93);

        static readonly Dictionary<string, object> Cache = new Dictionary<string, object>(StringComparer.Ordinal);
        static readonly List<Bitmap> KeepAlive = new List<Bitmap>();

        public static object Get(string id)
        {
            string key = id ?? "";
            lock (Cache)
            {
                if (Cache.TryGetValue(key, out object picture)) return picture;
                int size = key == "folioStyle" || key == "folioStyleIcon" ? 16 : 32;
                Bitmap bitmap = Draw(key, size);
                // Word keeps using the image while the ribbon lives, so the bitmap stays alive for the add-in's lifetime.
                KeepAlive.Add(bitmap);
                picture = PictureHost.ToPicture(bitmap);
                Cache[key] = picture;
                return picture;
            }
        }

        sealed class PictureHost : AxHost
        {
            PictureHost() : base(null) { }
            public static object ToPicture(Image image) => GetIPictureDispFromPicture(image);
        }

        static Bitmap Draw(string id, int size)
        {
            var bitmap = new Bitmap(size, size, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(bitmap))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                g.CompositingQuality = CompositingQuality.HighQuality;
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.Clear(Color.Transparent);
                g.ScaleTransform(size / 32f, size / 32f);
                switch (id)
                {
                    case "folioCite": DrawCite(g); break;
                    case "folioRefresh": DrawRefresh(g); break;
                    case "folioBibliography": DrawBibliography(g); break;
                    case "folioStyle":
                    case "folioStyleIcon": DrawStyle(g); break;
                    case "folioOpen": DrawFolio(g); break;
                }
            }
            return bitmap;
        }

        // MARK: Icons (drawn on a 32 x 32 grid)

        static void DrawCite(Graphics g)
        {
            FillRounded(g, Orange, new RectangleF(2, 2, 28, 28), 7);
            using (var glyph = CenteredGlyph("\u201C", "Georgia", 30, FontStyle.Bold, 16f, 16.6f))
            using (var white = new SolidBrush(Color.White))
                g.FillPath(white, glyph);
        }

        static void DrawRefresh(Graphics g)
        {
            using (var pen = new Pen(Blue, 3.4f) { StartCap = LineCap.Round, EndCap = LineCap.Round })
            {
                g.DrawArc(pen, 6, 6, 20, 20, 205, 105);
                g.DrawArc(pen, 6, 6, 20, 20, 25, 105);
            }
            using (var brush = new SolidBrush(Blue))
            {
                ArrowHead(g, brush, 16, 16, 10, 310, 5.2f, 3.6f);
                ArrowHead(g, brush, 16, 16, 10, 130, 5.2f, 3.6f);
            }
        }

        static void DrawBibliography(Graphics g)
        {
            using (var page = RoundRect(new RectangleF(5, 2.5f, 22, 27), 3.5f))
            {
                using (var fill = new SolidBrush(Cream)) g.FillPath(fill, page);
                using (var pen = new Pen(Navy, 2f) { LineJoin = LineJoin.Round }) g.DrawPath(pen, page);
            }
            using (var mark = new GraphicsPath())
            {
                mark.AddPolygon(new[]
                {
                    new PointF(18.2f, 3.6f), new PointF(23f, 3.6f), new PointF(23f, 11.4f),
                    new PointF(20.6f, 9.5f), new PointF(18.2f, 11.4f),
                });
                using (var fill = new SolidBrush(Orange)) g.FillPath(fill, mark);
            }
            using (var heading = new SolidBrush(Navy))
            using (var dot = new SolidBrush(Navy))
            using (var line = new SolidBrush(Slate))
            {
                FillRounded(g, heading, new RectangleF(9.5f, 9.2f, 6.2f, 2.6f), 1.3f);
                float[] ys = { 15.8f, 20.5f, 25.2f };
                foreach (float y in ys)
                {
                    g.FillEllipse(dot, 8.6f, y - 1.5f, 3f, 3f);
                    FillRounded(g, line, new RectangleF(13f, y - 1.25f, 9.4f, 2.5f), 1.25f);
                }
            }
        }

        static void DrawStyle(Graphics g)
        {
            using (var glyph = CenteredGlyph("A", "Segoe UI", 22, FontStyle.Bold, 16f, 12.4f))
            using (var navy = new SolidBrush(Navy))
                g.FillPath(navy, glyph);
            using (var pen = new Pen(Orange, 3f) { StartCap = LineCap.Round, EndCap = LineCap.Round })
                g.DrawLine(pen, 8f, 25.6f, 24f, 25.6f);
        }

        static void DrawFolio(Graphics g)
        {
            FillRounded(g, Navy, new RectangleF(2, 2, 28, 28), 7);
            FillRounded(g, Cream, new RectangleF(8, 8, 17, 18), 2.2f);
            using (var mark = new GraphicsPath())
            {
                mark.AddPolygon(new[]
                {
                    new PointF(17.4f, 5f), new PointF(22f, 5f), new PointF(22f, 13.2f),
                    new PointF(19.7f, 11.3f), new PointF(17.4f, 13.2f),
                });
                using (var fill = new SolidBrush(Orange)) g.FillPath(fill, mark);
            }
            using (var line = new SolidBrush(Color.FromArgb(150, 0x34, 0x3B, 0x48)))
            {
                FillRounded(g, line, new RectangleF(11.2f, 15.4f, 10.6f, 1.8f), 0.9f);
                FillRounded(g, line, new RectangleF(11.2f, 19.3f, 8.2f, 1.8f), 0.9f);
                FillRounded(g, line, new RectangleF(11.2f, 23.2f, 9.6f, 1.8f), 0.9f);
            }
        }

        // MARK: Drawing helpers

        static void FillRounded(Graphics g, Brush brush, RectangleF rect, float radius)
        {
            using (var path = RoundRect(rect, radius)) g.FillPath(brush, path);
        }

        static void FillRounded(Graphics g, Color color, RectangleF rect, float radius)
        {
            using (var brush = new SolidBrush(color)) FillRounded(g, brush, rect, radius);
        }

        static GraphicsPath RoundRect(RectangleF r, float radius)
        {
            var path = new GraphicsPath();
            float d = radius * 2f;
            if (d <= 0 || d > r.Width || d > r.Height)
            {
                path.AddRectangle(r);
                return path;
            }
            path.AddArc(r.X, r.Y, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        static GraphicsPath CenteredGlyph(string text, string fontFamily, float emSize, FontStyle style, float cx, float cy)
        {
            var path = new GraphicsPath();
            using (var family = new FontFamily(fontFamily))
                path.AddString(text, family, (int)style, emSize, new PointF(0, 0), StringFormat.GenericTypographic);
            RectangleF b = path.GetBounds();
            using (var m = new Matrix())
            {
                m.Translate(cx - (b.Left + b.Width / 2f), cy - (b.Top + b.Height / 2f));
                path.Transform(m);
            }
            return path;
        }

        static void ArrowHead(Graphics g, Brush brush, float cx, float cy, float r, float angleDegrees, float length, float halfWidth)
        {
            double a = angleDegrees * Math.PI / 180;
            float ex = cx + r * (float)Math.Cos(a);
            float ey = cy + r * (float)Math.Sin(a);
            // GDI+ arcs sweep clockwise, so the tangent at the arc endpoint points along (-sin, cos).
            float tx = -(float)Math.Sin(a);
            float ty = (float)Math.Cos(a);
            float nx = -ty;
            float ny = tx;
            var points = new[]
            {
                new PointF(ex + tx * length, ey + ty * length),
                new PointF(ex - tx * 0.6f + nx * halfWidth, ey - ty * 0.6f + ny * halfWidth),
                new PointF(ex - tx * 0.6f - nx * halfWidth, ey - ty * 0.6f - ny * halfWidth),
            };
            g.FillPolygon(brush, points);
        }
    }
}
