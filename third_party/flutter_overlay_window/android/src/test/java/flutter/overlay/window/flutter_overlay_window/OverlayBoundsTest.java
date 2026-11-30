package flutter.overlay.window.flutter_overlay_window;

import static org.junit.Assert.assertEquals;
import org.junit.Test;

public class OverlayBoundsTest {
    @Test
    public void matchParentUsesAvailableSizeInsteadOfStaleMeasurement() {
        assertEquals(900, OverlayBounds.resolveSize(-1, 100, 900));
    }

    @Test
    public void explicitAndWrapContentSizesAreLimitedToAvailableSpace() {
        assertEquals(900, OverlayBounds.resolveSize(1200, 100, 900));
        assertEquals(100, OverlayBounds.resolveSize(-2, 100, 900));
    }

    @Test
    public void topAlignedFullHeightStartsBelowStatusBar() {
        int height = OverlayBounds.resolveSize(-1, 100, 900);
        assertEquals(24, OverlayBounds.constrainPosition(800, height, 1000, 24, 924, -1));
    }

    @Test
    public void bottomAlignedWindowLeavesNavigationBarVisible() {
        assertEquals(76, OverlayBounds.constrainPosition(0, 100, 1000, 24, 924, 1));
        assertEquals(876, OverlayBounds.constrainPosition(1000, 100, 1000, 24, 924, 1));
    }

    @Test
    public void centeredWindowHonorsBothInsets() {
        assertEquals(-426, OverlayBounds.constrainPosition(-1000, 100, 1000, 24, 924, 0));
        assertEquals(374, OverlayBounds.constrainPosition(1000, 100, 1000, 24, 924, 0));
    }

    @Test
    public void fullCoverCanStillUseEntireScreen() {
        int height = OverlayBounds.resolveSize(-1, 100, 1000);
        assertEquals(1000, height);
        assertEquals(0, OverlayBounds.constrainPosition(100, height, 1000, 0, 1000, -1));
    }

    @Test
    public void landscapeFullBoundsAllowTopAndBottomEdgePlacement() {
        // 横屏 2400x1080 下完整可用高度 [0, 1080], 居中对齐 120px 窗口可直达顶/底边。
        assertEquals(-480, OverlayBounds.constrainPosition(-1000, 120, 1080, 0, 1080, 0));
        assertEquals(480, OverlayBounds.constrainPosition(1000, 120, 1080, 0, 1080, 0));
    }

    @Test
    public void scalePositionPreservesRelativeEdgeAcrossRotation() {
        // 竖屏 1080x2400 右上角(100x100 窗口: x=+490, y=-1150)旋转到横屏 2400x1080 -> 右上角(+1150, -490)。
        assertEquals(1150, OverlayBounds.scalePosition(490, 100, 1080, 2400, 0, 2400, 0));
        assertEquals(-490, OverlayBounds.scalePosition(-1150, 100, 2400, 1080, 0, 1080, 0));
        // 中心位置(0, 0)旋转后仍居中。
        assertEquals(0, OverlayBounds.scalePosition(0, 100, 1080, 2400, 0, 2400, 0));
        assertEquals(0, OverlayBounds.scalePosition(0, 100, 2400, 1080, 0, 1080, 0));
        // 左下角映射到左下角。
        assertEquals(-1150, OverlayBounds.scalePosition(-490, 100, 1080, 2400, 0, 2400, 0));
        assertEquals(490, OverlayBounds.scalePosition(1150, 100, 2400, 1080, 0, 1080, 0));
    }
}
