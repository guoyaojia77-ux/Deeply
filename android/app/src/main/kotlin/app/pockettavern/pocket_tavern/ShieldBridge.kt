package app.pockettavern.pocket_tavern

import android.content.Context

object ShieldBridge {
    private val loaded: Boolean = try {
        System.loadLibrary("deeply_shield")
        true
    } catch (_: Throwable) {
        false
    }

    @JvmStatic
    external fun u(context: Context, kind: Int, data: ByteArray): ByteArray?

    fun unseal(context: Context, kind: Int, data: ByteArray): ByteArray? {
        if (!loaded) return null
        return try {
            u(context, kind, data)
        } catch (_: Throwable) {
            null
        }
    }
}
