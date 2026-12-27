package com.orailnoor.privateagent

import android.content.Context

enum class MicrophoneOwner {
    none,
    gemini,
    kali,
}

object VoiceMicrophoneConfigBridge {
    private const val PREF_NAME = "voice_microphone_config"
    private const val ENABLED_KEY = "voice_microphone_exclusive_mode"
    private const val OWNER_KEY = "voice_microphone_owner"

    fun isEnabled(context: Context): Boolean {
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        return prefs.getBoolean(ENABLED_KEY, false)
    }

    fun setOwner(context: Context, owner: String) {
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        prefs.edit().putString(OWNER_KEY, owner).apply()
    }

    fun getOwner(context: Context): String {
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        return prefs.getString(OWNER_KEY, MicrophoneOwner.none.name)
            ?: MicrophoneOwner.none.name
    }

    fun setEnabled(context: Context, enabled: Boolean) {
        val prefs = context.getSharedPreferences(PREF_NAME, Context.MODE_PRIVATE)
        prefs.edit().putBoolean(ENABLED_KEY, enabled).apply()
        if (!enabled) {
            prefs.edit().putString(OWNER_KEY, MicrophoneOwner.none.name).apply()
        }
    }
}
