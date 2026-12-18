package dev.rdf.android_kotlin_plugins

import android.os.Build
import android.os.Parcel
import android.os.Parcelable
import android.util.Log
import com.bbflight.background_downloader.RetryConfig
import com.bbflight.background_downloader.bdJson
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlinx.parcelize.Parcelize
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Serializable
data class AppPayload(
    val id: Int,
    val label: String,
    val tags: List<String>,
)

@Parcelize
data class AppParcel(
    val title: String,
    val count: Int,
    val active: Boolean,
) : Parcelable

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val initial = runPluginChecks()
        Log.i(
            "RDF_KOTLIN_PLUGINS",
            "RDF_KOTLIN_PLUGINS_OK serialization=${initial["serializationOk"]} parcelize=${initial["parcelizeOk"]} bd=${initial["bdSerializationOk"]}",
        )
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.rdf.android_kotlin_plugins/check",
        ).setMethodCallHandler { call, result ->
            if (call.method == "verifyKotlinPlugins") {
                result.success(runPluginChecks())
            } else {
                result.notImplemented()
            }
        }
    }

    private fun runPluginChecks(): Map<String, Any> {
        val originalPayload = AppPayload(
            id = 42,
            label = "kotlin-plugins",
            tags = listOf("serializable", "parcelize"),
        )
        val encodedJson = Json.encodeToString(AppPayload.serializer(), originalPayload)
        val decodedPayload = Json.decodeFromString(AppPayload.serializer(), encodedJson)
        val serializationOk = decodedPayload == originalPayload

        val originalParcel = AppParcel(
            title = "parcel-check",
            count = 7,
            active = true,
        )
        val parcel = Parcel.obtain()
        val decodedParcel: AppParcel? = try {
            parcel.writeParcelable(originalParcel, 0)
            parcel.setDataPosition(0)
            if (Build.VERSION.SDK_INT >= 33) {
                parcel.readParcelable(AppParcel::class.java.classLoader, AppParcel::class.java)
            } else {
                @Suppress("DEPRECATION")
                parcel.readParcelable(AppParcel::class.java.classLoader)
            }
        } finally {
            parcel.recycle()
        }
        val parcelizeOk = decodedParcel == originalParcel

        val retryOriginal = RetryConfig(
            resetRetriesOnProgress = false,
            minProgressBytes = 2048L,
            maxTotalRetries = 5,
        )
        val retryJson = bdJson.encodeToString(retryOriginal)
        val retryDecoded = bdJson.decodeFromString<RetryConfig>(retryJson)
        val bdSerializationOk = retryDecoded == retryOriginal

        return mapOf(
            "serializationOk" to serializationOk,
            "parcelizeOk" to parcelizeOk,
            "bdSerializationOk" to bdSerializationOk,
            "json" to encodedJson,
            "id" to decodedPayload.id,
            "label" to decodedPayload.label,
            "tags" to decodedPayload.tags,
            "parcelTitle" to (decodedParcel?.title ?: ""),
            "parcelCount" to (decodedParcel?.count ?: -1),
            "parcelActive" to (decodedParcel?.active ?: false),
        )
    }
}
