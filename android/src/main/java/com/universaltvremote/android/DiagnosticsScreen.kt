package com.universaltvremote.android

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.InetSocketAddress
import java.net.Socket
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

object DiagnosticsLog {
    private val lock = Any()
    private val lines = ArrayDeque<String>()
    fun add(message: String) = synchronized(lock) {
        val stamp = SimpleDateFormat("HH:mm:ss.SSS", Locale.ROOT).format(Date())
        lines.addLast("$stamp $message")
        while (lines.size > 500) lines.removeFirst()
    }
    fun recent(): List<String> = synchronized(lock) { lines.toList() }
    fun clear() = synchronized(lock) { lines.clear() }
}

private data class Probe(val title: String, val ok: Boolean, val detail: String)

@Composable
fun DiagnosticsScreen(context: Context, devices: List<TvEndpoint>, onBack: () -> Unit) {
    val results = remember { mutableStateListOf<Probe>() }
    var logs by remember { mutableStateOf(DiagnosticsLog.recent()) }
    var running by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    val network = cm.activeNetwork
    val capabilities = network?.let(cm::getNetworkCapabilities)
    val wifi = capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
    val internet = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
    val microphone = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text("Диагностика", style = MaterialTheme.typography.headlineSmall)
                OutlinedButton(onClick = onBack) { Text("Назад") }
            }
            Text("Wi‑Fi: ${if (wifi) "подключён" else "нет"} · Интернет: ${if (internet) "доступен" else "не подтверждён"}")
            Text("Микрофон: ${if (microphone) "разрешён" else "разрешение не выдано"}")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(enabled = !running, onClick = {
                    running = true; results.clear(); DiagnosticsLog.add("Запущена проверка сети")
                    scope.launch {
                        val checks = mutableListOf(Probe("Wi‑Fi", wifi, if (wifi) "Телефон подключён к Wi‑Fi" else "Подключите телефон к локальной Wi‑Fi сети"))
                        for (device in devices) {
                            val ports = when (device.protocol) {
                                TvProtocol.ANDROID_V1, TvProtocol.ANDROID_V2 -> listOf(6466, 6467)
                                TvProtocol.TIZEN -> listOf(8002)
                                TvProtocol.WEBOS -> listOf(3001)
                            }
                            for (port in ports) {
                                val started = System.currentTimeMillis()
                                val ok = withContext(Dispatchers.IO) { runCatching { Socket().use { it.connect(InetSocketAddress(device.host, port), 2500) }; true }.getOrDefault(false) }
                                val elapsed = System.currentTimeMillis() - started
                                checks += Probe("${device.name} · TCP $port", ok, if (ok) "Порт открыт (${elapsed} мс)" else "Нет TCP-ответа")
                                DiagnosticsLog.add("Probe ${device.host}:$port ${if (ok) "open" else "closed"} (${elapsed}ms)")
                            }
                        }
                        if (devices.isEmpty()) checks += Probe("Сохранённые ТВ", false, "Добавьте устройство, чтобы проверить его порты")
                        results.addAll(checks); logs = DiagnosticsLog.recent(); running = false
                    }
                }) { Text("Запустить проверки") }
                Button(onClick = {
                    val content = DiagnosticsLog.recent().joinToString("\n").ifBlank { "Журнал пуст" }
                    val intent = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, "Universal TV Remote diagnostics").putExtra(Intent.EXTRA_TEXT, content)
                    context.startActivity(Intent.createChooser(intent, "Экспорт диагностики"))
                }) { Text("Экспорт") }
                OutlinedButton(onClick = { DiagnosticsLog.clear(); logs = emptyList() }) { Text("Очистить") }
            }
            if (running) CircularProgressIndicator()
            LazyColumn(verticalArrangement = Arrangement.spacedBy(6.dp), modifier = Modifier.weight(1f)) {
                items(results) { result -> Text("${if (result.ok) "✓" else "✕"} ${result.title}: ${result.detail}") }
                item { Text("Журнал событий", style = MaterialTheme.typography.titleMedium) }
                items(logs.asReversed()) { Text(it, style = MaterialTheme.typography.bodySmall) }
            }
        }
    }
}
