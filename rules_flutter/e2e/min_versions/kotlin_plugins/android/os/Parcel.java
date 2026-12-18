package android.os;

import java.util.ArrayList;
import java.util.List;

/** Minimal Parcel stub for testing the Kotlin parcelize compiler plugin offline. */
public final class Parcel {
  private final List<Object> values = new ArrayList<>();
  private int pos = 0;

  public void rewind() {
    pos = 0;
  }

  public void writeString(String val) {
    values.add(val);
  }

  public String readString() {
    return (String) values.get(pos++);
  }

  public void writeInt(int val) {
    values.add(val);
  }

  public int readInt() {
    return (Integer) values.get(pos++);
  }
}
