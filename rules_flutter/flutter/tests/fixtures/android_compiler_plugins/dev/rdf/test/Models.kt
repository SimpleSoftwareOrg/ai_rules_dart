package dev.rdf.test

import android.os.Parcelable
import kotlinx.parcelize.Parcelize

@TestMark
@Parcelize
data class ParcelUser(val name: String, val age: Int) : Parcelable
