package dev.rdf.android_agp8

import android.os.Bundle
import android.util.Log
import dev.rdf.payment.Payment
import dev.rdf.scanner.Scanner
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Log.i("rdf", Payment.terms() + ", " + getString(Scanner.title()) + ", " + getString(dev.rdf.scanner.R.string.scanner_title))
    }
}
