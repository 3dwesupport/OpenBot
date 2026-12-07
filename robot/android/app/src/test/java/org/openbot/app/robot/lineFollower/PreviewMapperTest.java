package org.openbot.app.robot.lineFollower;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertNull;

import org.junit.Test;

public class PreviewMapperTest {

  @Test
  public void sameAspect_scalesOnly() {
    PreviewMapper m = new PreviewMapper(1280, 720, 320, 180, false, false);
    assertArrayEquals(new float[] {80, 45}, m.viewToImage(320, 180), 0.01f);
  }

  @Test
  public void fitCenter_skipsSideBars() {
    // 16:9 picture in a wider view leaves 160 px bars left and right.
    PreviewMapper m = new PreviewMapper(1600, 720, 320, 180, false, false);
    assertArrayEquals(new float[] {0, 0}, m.viewToImage(160, 0), 0.01f);
    assertNull(m.viewToImage(100, 300));
  }

  @Test
  public void fitStart_hasNoOffset() {
    PreviewMapper m = new PreviewMapper(720, 1600, 180, 320, true, false);
    assertArrayEquals(new float[] {90, 160}, m.viewToImage(360, 640), 0.01f);
    assertNull(m.viewToImage(360, 1500));
  }

  @Test
  public void mirrored_flipsX() {
    PreviewMapper m = new PreviewMapper(320, 180, 320, 180, false, true);
    assertArrayEquals(new float[] {309, 20}, m.viewToImage(10, 20), 0.01f);
  }

  @Test
  public void imageToView_reversesViewToImage() {
    PreviewMapper m = new PreviewMapper(1600, 720, 320, 180, false, true);
    float[] image = m.viewToImage(500, 300);
    assertArrayEquals(new float[] {500, 300}, m.imageToView(image[0], image[1]), 0.01f);
  }
}
