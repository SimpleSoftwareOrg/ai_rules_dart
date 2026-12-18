package dev.rdf.minversions;

import android.os.Parcel;

public class MinKotlinPluginsTest {
    public static void main(String[] args) throws Exception {
        @SuppressWarnings("unchecked")
        android.os.Parcelable.Creator<MinParcelItem> creator =
                (android.os.Parcelable.Creator<MinParcelItem>) MinParcelItem.class.getField("CREATOR").get(null);
        Parcel parcel = new Parcel();
        MinParcelItem item = new MinParcelItem("min", 230);
        item.writeToParcel(parcel, 0);
        parcel.rewind();
        MinParcelItem decoded = creator.createFromParcel(parcel);
        if (!item.equals(decoded)) {
            throw new AssertionError("expected " + item + ", got " + decoded);
        }
        MinParcelItem[] arr = creator.newArray(2);
        if (arr.length != 2) {
            throw new AssertionError("expected newArray(2) length 2");
        }
    }
}
