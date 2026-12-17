package com.universaltvremote.android

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Small encrypted string store for protocol credentials. Legacy plaintext values are
 * encrypted in place synchronously before get() returns them. */
class EncryptedCredentialStore(context: Context, namespace: String, host: String, legacyPreferencesName: String) {
    private val normalizedHost = host.trim().lowercase()
    private val namespace = namespace.trim().lowercase()
    private val prefs = context.applicationContext.getSharedPreferences(legacyPreferencesName, Context.MODE_PRIVATE)
    private val storeId = sha256("${this.namespace}|$normalizedHost")
    private val alias = "com.universaltvremote.credentials.$storeId"

    fun get(entryKey: String): String? {
        val stored = prefs.getString(entryKey, null) ?: return null
        if (stored.startsWith(PREFIX)) return decrypt(entryKey, stored.removePrefix(PREFIX))
        // Migrate old plaintext preferences in place. Do not return the secret unless the
        // ciphertext has been durably committed, so a failed migration is visible to caller.
        return if (put(entryKey, stored)) stored else null
    }

    fun put(entryKey: String, value: String): Boolean = runCatching {
        val iv = ByteArray(12).also(java.security.SecureRandom()::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(), GCMParameterSpec(128, iv))
        cipher.updateAAD(aad(entryKey))
        val encrypted = iv + cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        prefs.edit().putString(entryKey, PREFIX + Base64.encodeToString(encrypted, Base64.NO_WRAP)).commit()
    }.getOrDefault(false)

    fun remove(entryKey: String): Boolean = prefs.edit().remove(entryKey).commit()

    private fun decrypt(entryKey: String, encoded: String): String? = runCatching {
        val payload = Base64.decode(encoded, Base64.NO_WRAP)
        require(payload.size > 12) { "Credential ciphertext is truncated" }
        val iv = payload.copyOfRange(0, 12)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, iv))
        cipher.updateAAD(aad(entryKey))
        String(cipher.doFinal(payload.copyOfRange(12, payload.size)), Charsets.UTF_8)
    }.getOrNull()

    private fun key(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build())
        }.generateKey()
    }

    private fun aad(entryKey: String) = "$namespace|$normalizedHost|$entryKey".toByteArray(Charsets.UTF_8)

    companion object {
        private const val PREFIX = "enc:v1:"
        private fun sha256(value: String) = MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
    }
}
