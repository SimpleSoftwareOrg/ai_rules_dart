package dev.rdf.test;

import android.os.Parcel;

public final class ParcelizeAndKaptTest {
  public static void main(String[] args) {
    ParcelUser user = new ParcelUser("alice", 42);
    if (user.describeContents() != 0) {
      throw new AssertionError("expected describeContents() == 0, got " + user.describeContents());
    }
    Parcel parcel = new Parcel();
    user.writeToParcel(parcel, 0);
    parcel.rewind();
    ParcelUser restored = ParcelUser.CREATOR.createFromParcel(parcel);
    if (!user.equals(restored)) {
      throw new AssertionError("round-trip mismatch: " + restored);
    }
    if (!"ParcelUser".equals(ParcelUserMarked.marked())) {
      throw new AssertionError("kapt processor did not generate ParcelUserMarked");
    }
  }
}
