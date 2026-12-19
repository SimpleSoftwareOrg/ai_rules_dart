package android.os;

/** Minimal Parcelable stub for testing the Kotlin parcelize compiler plugin offline. */
public interface Parcelable {
  int describeContents();

  void writeToParcel(Parcel dest, int flags);

  interface Creator<T> {
    T createFromParcel(Parcel source);

    T[] newArray(int size);
  }
}
