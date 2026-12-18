package dev.rdf.minversions

import android.os.Parcelable
import kotlinx.parcelize.Parcelize

@Parcelize
data class MinParcelItem(val name: String, val count: Int) : Parcelable
