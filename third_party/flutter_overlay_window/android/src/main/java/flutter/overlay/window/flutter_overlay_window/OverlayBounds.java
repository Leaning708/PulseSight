package flutter.overlay.window.flutter_overlay_window;

final class OverlayBounds {
    private OverlayBounds() {}

    static int resolveSize(int requested, int measured, int available) {
        if (requested == -1) return available;
        return Math.min(requested > 0 ? requested : measured, available);
    }

    // alignment: -1 = start, 0 = center, 1 = end.
    static int constrainPosition(int position, int size, int screenSize,
                                 int start, int end, int alignment) {
        int min;
        int max;
        if (alignment < 0) {
            min = start;
            max = end - size;
        } else if (alignment > 0) {
            min = screenSize - end;
            max = screenSize - start - size;
        } else {
            min = start - (screenSize - size) / 2;
            max = end - (screenSize + size) / 2;
        }
        return Math.max(min, Math.min(position, max));
    }

    /**
     * [PulseSight 补丁] 按比例把旧屏幕尺寸下的坐标映射到新屏幕尺寸下,
     * 使得竖屏/横屏旋转时贴边或偏心位置能保持相对比例而非被原地裁切。
     */
    static int scalePosition(int oldPos, int size, int oldScreen, int newScreen,
                             int newStart, int newEnd, int alignment) {
        int oldMin;
        int oldMax;
        int newMin;
        int newMax;
        if (alignment < 0) {
            oldMin = 0;
            oldMax = Math.max(0, oldScreen - size);
            newMin = newStart;
            newMax = newEnd - size;
        } else if (alignment > 0) {
            oldMin = 0;
            oldMax = Math.max(0, oldScreen - size);
            newMin = newScreen - newEnd;
            newMax = newScreen - newStart - size;
        } else {
            oldMin = -(oldScreen - size) / 2;
            oldMax = (oldScreen - size) / 2;
            newMin = newStart - (newScreen - size) / 2;
            newMax = newEnd - (newScreen + size) / 2;
        }
        double ratio = oldMax > oldMin
                ? Math.max(0.0, Math.min(1.0, (double) (oldPos - oldMin) / (oldMax - oldMin)))
                : 0.5;
        int scaled = (int) Math.round(newMin + ratio * (newMax - newMin));
        return Math.max(newMin, Math.min(scaled, newMax));
    }
}
