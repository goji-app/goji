using System;
using System.Windows;
using System.Windows.Media;

namespace GodjiVpn.Controls
{
    /// Сугробы на буквах по настоящему контуру шрифта: копия букв, сдвинутая вверх, минус копия,
    /// сдвинутая вниз. Остаётся полоса вдоль каждой верхней кромки — на плоских верхушках, дугах «О»
    /// и на дне внутренних просветов; на вертикалях ничего не остаётся, как и у настоящего снега.
    internal static class SnowRim
    {
        public static Geometry? Build(Geometry glyphs, double em)
        {
            if (glyphs == null || glyphs.IsEmpty()) return null;
            try
            {
                double lift = Math.Max(1.2, em * 0.019), depth = Math.Max(1.8, em * 0.038);
                Geometry Shift(double dx, double dy)
                {
                    var g = glyphs.Clone();
                    g.Transform = new TranslateTransform(dx, dy);
                    return g;
                }
                // Снег держится только на почти горизонтальных кромках: копии, сдвинутые вниз-влево и
                // вниз-вправо, съедают его на наклонных штрихах (V, N, А), оставляя шапки на верхушках.
                Geometry rim = Shift(0, -lift);
                foreach (var (dx, dy) in new[] { (0.0, depth), (-depth, depth), (depth, depth) })
                    rim = Geometry.Combine(rim, Shift(dx, dy), GeometryCombineMode.Exclude, null);
                return RoundDrifts(rim, em);
            }
            catch (System.InvalidOperationException) { return null; }
        }

        private static Geometry RoundDrifts(Geometry rim, double em)
        {
            var polygon = rim.GetFlattenedPathGeometry();
            var snow = new StreamGeometry { FillRule = polygon.FillRule };
            Point Shape(Point point)
            {
                double phase = point.X / em;
                double shift = em * (0.011 * Math.Sin(19 * phase) + 0.005 * Math.Sin(37 * phase + point.Y / em * 3));
                return new Point(point.X, point.Y + shift);
            }

            using (var outline = snow.Open())
            {
                foreach (var figure in polygon.Figures)
                {
                    var previous = figure.StartPoint;
                    outline.BeginFigure(Shape(previous), figure.IsFilled, figure.IsClosed);
                    void AddEdge(Point end)
                    {
                        var vector = end - previous;
                        var steps = Math.Max(1, (int)Math.Ceiling(vector.Length / Math.Max(1, em * 0.025)));
                        for (int i = 1; i <= steps; i++)
                            outline.LineTo(Shape(previous + vector * ((double)i / steps)), true, true);
                        previous = end;
                    }

                    foreach (var segment in figure.Segments)
                    {
                        if (segment is PolyLineSegment polyline)
                            foreach (var point in polyline.Points) AddEdge(point);
                        else if (segment is LineSegment line)
                            AddEdge(line.Point);
                    }
                    if (figure.IsClosed) AddEdge(figure.StartPoint);
                }
            }
            return snow;
        }

        private static readonly Brush Bright = FrozenBrush(Color.FromRgb(247, 251, 255));
        private static readonly Brush Cool = FrozenBrush(Color.FromRgb(218, 232, 245));
        private static readonly Brush Shadow = FrozenBrush(Color.FromArgb(165, 103, 140, 174));

        private static Brush FrozenBrush(Color color)
        {
            var brush = new SolidColorBrush(color);
            brush.Freeze();
            return brush;
        }

        public static void Draw(DrawingContext dc, Geometry rim, double em, bool light)
        {
            dc.PushTransform(new TranslateTransform(0, Math.Max(0.6, em * 0.009)));
            dc.DrawGeometry(Shadow, null, rim);
            dc.Pop();
            dc.DrawGeometry(light ? Cool : Bright, null, rim);
        }
    }
}
