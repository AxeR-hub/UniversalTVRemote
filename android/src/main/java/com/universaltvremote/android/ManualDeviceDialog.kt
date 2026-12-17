package com.universaltvremote.android

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.net.Inet6Address
import java.net.InetAddress

/** Manual numeric-address entry. Validation is local-only and never probes or resolves hosts. */
@Composable
fun ManualDeviceDialog(onAdd: (TvEndpoint) -> Unit, onDismiss: () -> Unit) {
    var host by remember { mutableStateOf("") }
    var protocol by remember { mutableStateOf(TvProtocol.ANDROID_V2) }
    var expanded by remember { mutableStateOf(false) }
    val valid = remember(host) { isNumericIpLiteral(host.trim()) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Добавить телевизор вручную") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(
                    value = host,
                    onValueChange = { host = it.trim() },
                    label = { Text("IP-адрес") },
                    supportingText = { Text(if (host.isBlank() || valid) "Введите IPv4 или IPv6 адрес" else "Укажите числовой IP-адрес, без имени хоста") },
                    isError = host.isNotBlank() && !valid,
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth()
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    TextButton(onClick = { expanded = true }) { Text(protocol.label()) }
                    DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
                        TvProtocol.entries.forEach { item ->
                            DropdownMenuItem(text = { Text(item.label()) }, onClick = { protocol = item; expanded = false })
                        }
                    }
                    Text("Порт ${protocol.port()}", modifier = Modifier.padding(top = 12.dp))
                }
            }
        },
        confirmButton = {
            Button(enabled = valid, onClick = {
                val address = host.trim()
                onAdd(TvEndpoint("TV $address", address, protocol.port(), protocol))
            }) { Text("Добавить") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Отмена") } }
    )
}

private fun TvProtocol.label(): String = when (this) {
    TvProtocol.ANDROID_V1 -> "Android TV Remote v1"
    TvProtocol.ANDROID_V2 -> "Android TV / Google TV"
    TvProtocol.WEBOS -> "LG webOS"
    TvProtocol.TIZEN -> "Samsung Tizen"
}

private fun TvProtocol.port(): Int = when (this) {
    TvProtocol.ANDROID_V1, TvProtocol.ANDROID_V2 -> 6466
    TvProtocol.WEBOS -> 3001
    TvProtocol.TIZEN -> 8002
}

/** Rejects hostnames before parsing, so validation cannot trigger DNS or network access. */
internal fun isNumericIpLiteral(value: String): Boolean {
    if (value.isEmpty() || value.any { it.isWhitespace() } || '%' in value) return false
    if (':' !in value) {
        val parts = value.split('.')
        return parts.size == 4 && parts.all { part ->
            part.isNotEmpty() && part.all(Char::isDigit) && part.toIntOrNull()?.let { it in 0..255 } == true
        }
    }
    if (value.any { !(it.isDigit() || it.lowercaseChar() in 'a'..'f' || it == ':' || it == '.') }) return false
    return runCatching {
        InetAddress.getByName(value) is Inet6Address
    }.getOrDefault(false)
}
