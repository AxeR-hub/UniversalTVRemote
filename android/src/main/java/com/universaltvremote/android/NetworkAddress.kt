package com.universaltvremote.android

/** Formats raw IPv6 literals for URL authorities and compares decoded zone identifiers. */
internal fun hostAuthority(value: String): String {
    val host = value.trim().removePrefix("[").removeSuffix("]")
    return if (host.contains(':')) "[${host.replace("%", "%25")}]" else host
}

internal fun normalizedHost(value: String): String = value.trim().removePrefix("[").removeSuffix("]")
    .replace("%25", "%").lowercase()
