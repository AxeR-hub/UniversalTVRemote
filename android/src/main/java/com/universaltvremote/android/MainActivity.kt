package com.universaltvremote.android

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Bundle
import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.withContext

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { MaterialTheme { TvRemoteApp(this) } }
    }
}

@Composable
private fun TvRemoteApp(context: Context) {
    val shelf = remember { DeviceShelf(context) }
    val devices = remember { mutableStateListOf<TvEndpoint>().apply { addAll(shelf.load()) } }
    val favorites = remember { mutableStateOf(shelf.favorites()) }
    val dlnaDevices = remember { mutableStateListOf<DlnaEndpoint>() }
    var selected by remember { mutableStateOf<TvEndpoint?>(null) }
    var remote by remember { mutableStateOf<AndroidRemote?>(null) }
    var legacy by remember { mutableStateOf<LegacyAndroidRemote?>(null) }
    var tizen by remember { mutableStateOf<TizenRemote?>(null) }
    var webos by remember { mutableStateOf<WebOsRemote?>(null) }
    var dlna by remember { mutableStateOf<DlnaRemote?>(null) }
    var selectedDlna by remember { mutableStateOf<DlnaEndpoint?>(null) }
    var mediaUri by remember { mutableStateOf("") }
    var scanning by remember { mutableStateOf(false) }
    var pairing by remember { mutableStateOf(false) }
    var pin by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var status by remember { mutableStateOf("Подключите телефон и телевизор к одной Wi-Fi сети") }
    var showDiagnostics by remember { mutableStateOf(false) }
    var showManualAdd by remember { mutableStateOf(false) }
    val voice = remember { AndroidVoiceInput(context) }
    val voicePermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) voice.start({ text = it }, { status = it }) else status = "Разрешите доступ к микрофону для голосового ввода"
    }
    DisposableEffect(voice) { onDispose { voice.destroy() } }
    val scope = rememberCoroutineScope()

    if (showDiagnostics) {
        DiagnosticsScreen(context, devices, onBack = { showDiagnostics = false })
        return
    }

    fun scan() {
        if (scanning) return
        DiagnosticsLog.add("Поиск устройств запущен")
        scanning = true; dlnaDevices.clear(); status = "Поиск Android TV, Samsung, LG и DLNA…"
        val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val lock = wifi.createMulticastLock("tvremote-mdns").apply { setReferenceCounted(false); acquire() }
        val nsd = context.getSystemService(Context.NSD_SERVICE) as NsdManager
        val foundNames = mutableSetOf<String>()
        val listeners = mutableListOf<NsdManager.DiscoveryListener>()
        var foundAny = false
        fun mergeEndpoint(endpoint: TvEndpoint) {
            foundAny = true
            val existing = devices.indexOfFirst { it.host.equals(endpoint.host, ignoreCase = true) && it.protocol == endpoint.protocol }
            if (existing < 0) {
                devices.add(endpoint)
                shelf.save(endpoint)
            } else {
                val previous = devices[existing]
                if (previous.name.startsWith("TV ") && !endpoint.name.startsWith("TV ")) {
                    val named = previous.copy(name = endpoint.name)
                    devices[existing] = named
                    shelf.save(named)
                }
            }
            // Keep an existing friendly name; replace only a generic subnet-probe label.
        }
        fun browse(serviceType: String) {
            val listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(type: String) = Unit
                override fun onStartDiscoveryFailed(type: String, error: Int) { nsd.stopServiceDiscovery(this) }
                override fun onStopDiscoveryFailed(type: String, error: Int) = Unit
                override fun onDiscoveryStopped(type: String) = Unit
                override fun onServiceLost(service: NsdServiceInfo) = Unit
                override fun onServiceFound(service: NsdServiceInfo) {
                    // A TV may advertise multiple remote protocols under the same name.
                    if (!foundNames.add("$serviceType|${service.serviceName}")) return
                    nsd.resolveService(service, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(info: NsdServiceInfo, error: Int) = Unit
                        override fun onServiceResolved(info: NsdServiceInfo) {
                            val host = info.host?.hostAddress ?: return
                            val port = when (serviceType) {
                                "_androidtvremote2._tcp." -> 6466
                                "_androidtvremote._tcp." -> 6466
                                "_samsungmsf._tcp." -> 8002
                                "_lge-remote-control._tcp." -> 3001
                                else -> info.port.takeIf { it > 0 } ?: 6466
                            }
                            val protocol = when (serviceType) {
                                "_androidtvremote._tcp." -> TvProtocol.ANDROID_V1
                                "_samsungmsf._tcp." -> TvProtocol.TIZEN
                                "_lge-remote-control._tcp." -> TvProtocol.WEBOS
                                else -> TvProtocol.ANDROID_V2
                            }
                            val endpoint = TvEndpoint(info.serviceName, host, port, protocol)
                            mergeEndpoint(endpoint)
                        }
                    })
                }
            }
            listeners += listener
            runCatching { nsd.discoverServices(serviceType, NsdManager.PROTOCOL_DNS_SD, listener) }
        }
        browse("_androidtvremote2._tcp.")
        browse("_androidtvremote._tcp.")
        browse("_samsungmsf._tcp.")
        browse("_lge-remote-control._tcp.")
        scope.launch {
            val probeTask = async(Dispatchers.IO) { runCatching { SubnetProbe(context).scan(8_000) }.getOrDefault(emptyList()) }
            val ssdpTask = async(Dispatchers.IO) { runCatching { DlnaRemote.discover(4_500) }.getOrDefault(emptyList()) }
            val probeResults = withTimeoutOrNull(9_000) { probeTask.await() }.orEmpty()
            probeResults.forEach(::mergeEndpoint)
            val dlnaResults = withTimeoutOrNull(9_000) { ssdpTask.await() }.orEmpty()
            dlnaDevices.addAll(dlnaResults)
            if (dlnaResults.isNotEmpty()) foundAny = true
            listeners.forEach { runCatching { nsd.stopServiceDiscovery(it) } }
            runCatching { lock.release() }
            scanning = false
            status = if (!foundAny) "Новые ТВ не найдены. Сохранённые устройства оставлены в списке." else "Поиск завершён. Выберите телевизор для подключения."
        }
    }

    Surface(modifier = Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Column(Modifier.fillMaxSize().padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("TV Remote", style = MaterialTheme.typography.headlineMedium)
            Text(status, style = MaterialTheme.typography.bodyMedium)
            TextButton(onClick = { showDiagnostics = true }) { Text("Диагностика сети") }
            if (remote == null && legacy == null && tizen == null && webos == null && dlna == null) {
                OutlinedButton(onClick = { showManualAdd = true }) { Text("Добавить телевизор по IP") }
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Button(onClick = { scan() }, enabled = !scanning) { Text(if (scanning) "Ищем…" else "Найти телевизоры") }
                    if (scanning) CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp)
                }
                LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(devices.sortedWith(compareByDescending<TvEndpoint> { favorites.value.contains(shelf.id(it)) }.thenBy { it.name })) { device ->
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        OutlinedButton(onClick = {
                            selected = device
                            if (device.protocol == TvProtocol.TIZEN) {
                                status = "Подтвердите запрос подключения на Samsung TV…"
                                scope.launch {
                                    val driver = TizenRemote(context, device.host)
                                    val outcome = withContext(Dispatchers.IO) { runCatching { driver.pair(); driver.connect(); driver } }
                                    outcome.onSuccess { tizen = it; status = "Подключено к Samsung TV" }
                                        .onFailure { driver.disconnect(); status = it.message ?: "Не удалось подключиться"; selected = null }
                                }
                            } else if (device.protocol == TvProtocol.WEBOS) {
                                status = "Подтвердите запрос подключения на LG TV…"
                                scope.launch {
                                    val driver = WebOsRemote(context, device.host)
                                    val outcome = withContext(Dispatchers.IO) { runCatching { driver.pair(); driver.connect(); driver } }
                                    outcome.onSuccess { webos = it; status = "Сопряжено с LG webOS" }
                                        .onFailure { driver.disconnect(); status = it.message ?: "Не удалось подключиться"; selected = null }
                                }
                            } else { pin = ""; pairing = true }
                        }, modifier = Modifier.weight(1f)) {
                            Column(Modifier.fillMaxWidth()) {
                                Text(device.name)
                                Text("${device.host}:${device.port}", style = MaterialTheme.typography.bodySmall)
                            }
                        }
                        TextButton(onClick = { favorites.value = shelf.toggleFavorite(device) }) { Text(if (favorites.value.contains(shelf.id(device))) "★" else "☆") }
                        TextButton(onClick = { devices.remove(device); shelf.remove(device); favorites.value = shelf.favorites() }) { Text("×") }
                        }
                    }
                }
                Text("DLNA-плееры", style = MaterialTheme.typography.titleMedium)
                LazyColumn(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    items(dlnaDevices) { endpoint ->
                        OutlinedButton(onClick = {
                            status = "Подключение к ${endpoint.name}…"
                            scope.launch {
                                val driver = DlnaRemote(endpoint)
                                val result = runCatching { driver.connect() }
                                result.onSuccess { selectedDlna = endpoint; dlna = driver; status = "Подключено к DLNA" }
                                    .onFailure { status = it.message ?: "Ошибка DLNA" }
                            }
                        }, modifier = Modifier.fillMaxWidth()) {
                            Column(Modifier.fillMaxWidth()) { Text(endpoint.name); Text(endpoint.host, style = MaterialTheme.typography.bodySmall) }
                        }
                    }
                }
            } else {
                Text("Подключено: ${selectedDlna?.name ?: selected?.name ?: "Android TV"}", style = MaterialTheme.typography.titleMedium)
                if (dlna != null) {
                    DlnaControls(dlna!!, mediaUri, { mediaUri = it }, scope, { status = it })
                    TextButton(onClick = { dlna = null; selectedDlna = null; status = "Соединение закрыто" }) { Text("Отключить") }
                } else if (webos != null) {
                    WebOsControls(webos!!, text, { text = it }, scope, { status = it }, {
                        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) voice.start({ text = it }, { status = it })
                        else voicePermission.launch(Manifest.permission.RECORD_AUDIO)
                    })
                    AppShortcuts { id -> scope.launch { runCatching { withContext(Dispatchers.IO) { webos?.launch(webosAppId(id)!!) } }.onFailure { status = it.message ?: "Ошибка запуска" } } }
                    TextButton(onClick = { webos?.disconnect(); webos = null; selected = null; status = "Соединение закрыто" }) { Text("Отключить") }
                } else if (tizen != null) {
                    TizenControls(tizen!!, text, { text = it }, scope, { status = it }, {
                        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) voice.start({ text = it }, { status = it })
                        else voicePermission.launch(Manifest.permission.RECORD_AUDIO)
                    })
                    AppShortcuts { id -> scope.launch { runCatching { withContext(Dispatchers.IO) { tizen?.launch(tizenAppId(id)!!) } }.onFailure { status = it.message ?: "Ошибка запуска" } } }
                    TextButton(onClick = { tizen?.disconnect(); tizen = null; selected = null; status = "Соединение закрыто" }) { Text("Отключить") }
                } else if (legacy != null) {
                    AndroidControls(null, legacy, text, { text = it }, scope, { status = it }, {
                        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) voice.start({ text = it }, { status = it })
                        else voicePermission.launch(Manifest.permission.RECORD_AUDIO)
                    })
                    TextButton(onClick = { legacy?.close(); legacy = null; selected = null; status = "Соединение закрыто" }) { Text("Отключить") }
                } else {
                    AndroidControls(remote, null, text, { text = it }, scope, { status = it }, {
                        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) voice.start({ text = it }, { status = it })
                        else voicePermission.launch(Manifest.permission.RECORD_AUDIO)
                    }, isTcl = selected?.name?.let { listOf("tcl", "thomson", "uniontv", "v8-r41kt01").any(it.lowercase()::contains) } == true)
                    AppShortcuts { id -> scope.launch { runCatching { withContext(Dispatchers.IO) { remote?.launchApp(id) ?: error("Нет соединения") } }.onFailure { status = it.message ?: "Ошибка запуска" } } }
                    TextButton(onClick = { remote?.close(); remote = null; selected = null; status = "Соединение закрыто" }) { Text("Отключить") }
                }
            }
        }
    }

    if (pairing && selected != null) {
        AlertDialog(
            onDismissRequest = { if (!pairing) selected = null },
            title = { Text("Сопряжение с ${selected!!.name}") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(if (selected?.protocol == TvProtocol.ANDROID_V1) "Введите четырёхзначный код Android TV Remote v1." else "Введите шестизначный код, который показывает телевизор.")
                    OutlinedTextField(pin, { pin = it.filter { c -> c.isLetterOrDigit() }.take(if (selected?.protocol == TvProtocol.ANDROID_V1) 4 else 6).uppercase() }, label = { Text("Код с экрана ТВ") }, singleLine = true)
                }
            },
            confirmButton = { Button(onClick = {
                val endpoint = selected ?: return@Button
                pairing = false; status = "Сопряжение и подключение…"
                scope.launch {
                    if (endpoint.protocol == TvProtocol.ANDROID_V1) {
                        val created = LegacyAndroidRemote(context, endpoint)
                        val result = withContext(Dispatchers.IO) { runCatching { created.pair(pin); created.connect(); created } }
                        result.onSuccess { legacy = it; status = "Подключено" }.onFailure { created.close(); status = it.message ?: "Ошибка сопряжения"; selected = null }
                    } else {
                        val created = AndroidRemote(context, endpoint)
                        val result = withContext(Dispatchers.IO) { runCatching { created.pair(pin); created.connect(); created } }
                        result.onSuccess { remote = it; status = "Подключено" }.onFailure { created.close(); status = it.message ?: "Не удалось подключиться"; selected = null }
                    }
                }
            }, enabled = pin.length == if (selected?.protocol == TvProtocol.ANDROID_V1) 4 else 6) { Text("Подключить") } },
            dismissButton = { TextButton(onClick = { pairing = false; selected = null }) { Text("Отмена") } }
        )
    }

    if (showManualAdd) {
        ManualDeviceDialog(
            onDismiss = { showManualAdd = false },
            onAdd = { endpoint ->
                val exists = devices.any { it.host.equals(endpoint.host, ignoreCase = true) && it.protocol == endpoint.protocol }
                if (!exists) {
                    devices.add(endpoint)
                    shelf.save(endpoint)
                }
                showManualAdd = false
                status = if (exists) "Это устройство уже есть в списке" else "${endpoint.name} добавлен в список"
            }
        )
    }
}

@Composable
private fun AndroidControls(
    remote: AndroidRemote?, legacy: LegacyAndroidRemote?, text: String, onText: (String) -> Unit,
    scope: kotlinx.coroutines.CoroutineScope, report: (String) -> Unit, onVoice: () -> Unit, isTcl: Boolean = false
) {
    fun key(value: AndroidRemote.RemoteKey) { scope.launch {
        runCatching { withContext(Dispatchers.IO) { if (legacy != null) legacy.press(value) else remote?.press(value) ?: error("Нет соединения") } }
            .onFailure { report(it.message ?: "Ошибка команды") }
    } }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp), modifier = Modifier.fillMaxWidth()) {
            RemoteButton("▲") { key(AndroidRemote.RemoteKey.UP) }
            Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                RemoteButton("◀") { key(AndroidRemote.RemoteKey.LEFT) }; RemoteButton("OK") { key(AndroidRemote.RemoteKey.OK) }; RemoteButton("▶") { key(AndroidRemote.RemoteKey.RIGHT) }
            }
            RemoteButton("▼") { key(AndroidRemote.RemoteKey.DOWN) }
        }
        Row(horizontalArrangement = Arrangement.SpaceEvenly, modifier = Modifier.fillMaxWidth()) {
            RemoteButton("Back") { key(AndroidRemote.RemoteKey.BACK) }; RemoteButton("Home") { key(AndroidRemote.RemoteKey.HOME) }; RemoteButton("Menu") { key(AndroidRemote.RemoteKey.MENU) }
        }
        Row(horizontalArrangement = Arrangement.SpaceEvenly, modifier = Modifier.fillMaxWidth()) {
            RemoteButton("Vol −") { key(AndroidRemote.RemoteKey.VOLUME_DOWN) }; RemoteButton("Mute") { key(AndroidRemote.RemoteKey.MUTE) }; RemoteButton("Vol +") { key(AndroidRemote.RemoteKey.VOLUME_UP) }
        }
        Row(horizontalArrangement = Arrangement.SpaceEvenly, modifier = Modifier.fillMaxWidth()) {
            RemoteButton("Ch −") { key(AndroidRemote.RemoteKey.CHANNEL_DOWN) }; RemoteButton("Info") { key(AndroidRemote.RemoteKey.INFO) }; RemoteButton("Ch +") { key(AndroidRemote.RemoteKey.CHANNEL_UP) }
        }
        Row(horizontalArrangement = Arrangement.SpaceEvenly, modifier = Modifier.fillMaxWidth()) {
            RemoteButton("⏯") { key(AndroidRemote.RemoteKey.PLAY_PAUSE) }; RemoteButton("Power") { key(AndroidRemote.RemoteKey.POWER) }; RemoteButton("Source") { key(AndroidRemote.RemoteKey.SOURCE) }
        }
        Row(horizontalArrangement = Arrangement.SpaceEvenly, modifier = Modifier.fillMaxWidth()) {
            RemoteButton("Stop") { key(AndroidRemote.RemoteKey.STOP) }; RemoteButton("Rew") { key(AndroidRemote.RemoteKey.REWIND) }; RemoteButton("FF") { key(AndroidRemote.RemoteKey.FAST_FORWARD) }
        }
        if (legacy == null && isTcl) RemoteButton("⚙ TV Settings") { key(AndroidRemote.RemoteKey.TCL_SETTINGS) }
        if (legacy == null) {
            OutlinedTextField(text, onText, label = { Text("Ввод текста на ТВ") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = onVoice) { Text("🎙 Голос") }
                Button(onClick = {
                    val value = text
                    key(AndroidRemote.RemoteKey.SEARCH)
                    scope.launch {
                        delay(700)
                        runCatching { withContext(Dispatchers.IO) { remote?.sendText(value) ?: error("Нет соединения") } }
                            .onFailure { report(it.message ?: "Не удалось отправить текст") }
                    }
                }) { Text("Отправить") }
            }
        } else {
            Text("Android TV Remote v1 не поддерживает ввод текста и голосовой поиск.")
        }
    }
}

@Composable
private fun WebOsControls(remote: WebOsRemote, text: String, onText: (String) -> Unit, scope: kotlinx.coroutines.CoroutineScope, report: (String) -> Unit, onVoice: () -> Unit) {
    fun button(name: String) { scope.launch { runCatching { withContext(Dispatchers.IO) { remote.press(name) } }.onFailure { report(it.message ?: "Ошибка webOS") } } }
    fun appRequest(action: suspend () -> Unit) { scope.launch { runCatching { withContext(Dispatchers.IO) { action() } }.onFailure { report(it.message ?: "Ошибка webOS") } } }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) { RemoteButton("▲") { button("UP") } }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("◀") { button("LEFT") }; RemoteButton("OK") { button("ENTER") }; RemoteButton("▶") { button("RIGHT") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) { RemoteButton("▼") { button("DOWN") } }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Back") { button("BACK") }; RemoteButton("Home") { button("HOME") }; RemoteButton("Menu") { button("MENU") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Vol −") { button("VOLUMEDOWN") }; RemoteButton("Mute") { button("MUTE") }; RemoteButton("Vol +") { button("VOLUMEUP") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Ch −") { button("CHANNELDOWN") }; RemoteButton("Info") { button("INFO") }; RemoteButton("Ch +") { button("CHANNELUP") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Power") { button("POWER") }; RemoteButton("Input") { button("INPUT") }; RemoteButton("Search") { button("SEARCH") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("⏯") { button("PLAY/PAUSE") }; RemoteButton("Stop") { button("STOP") }; RemoteButton("Rew") { button("REWIND") }; RemoteButton("FF") { button("FF") }
        }
        var volume by remember { mutableStateOf(50f) }
        Text("Громкость ${volume.toInt()}%")
        androidx.compose.material3.Slider(volume, { volume = it }, valueRange = 0f..100f, onValueChangeFinished = { appRequest { remote.volume(volume.toInt()) } })
        DriverTextInput(text, onText, scope, report, onVoice) { value -> appRequest { remote.text(value) } }
        if (remote.hasPointer) PointerPad(
            onMove = { dx, dy -> scope.launch { withContext(Dispatchers.IO) { remote.pointer(dx, dy) } } },
            onClick = { scope.launch { withContext(Dispatchers.IO) { remote.clickPointer() } } }
        )
        if (remote.hasPointer) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Scroll ↑") { scope.launch { withContext(Dispatchers.IO) { remote.scrollPointer(0, -120) } } }
            RemoteButton("Scroll ↓") { scope.launch { withContext(Dispatchers.IO) { remote.scrollPointer(0, 120) } } }
        }
    }
}

@Composable
private fun DlnaControls(remote: DlnaRemote, uri: String, onUri: (String) -> Unit, scope: kotlinx.coroutines.CoroutineScope, report: (String) -> Unit) {
    fun run(action: suspend () -> Unit) { scope.launch { runCatching { action() }.onFailure { report(it.message ?: "Ошибка DLNA") } } }
    var volume by remember { mutableStateOf(50f) }
    var muted by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        OutlinedTextField(uri, onUri, label = { Text("URL медиа") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
        Button(onClick = { run { remote.play(uri) } }, enabled = uri.isNotBlank()) { Text("Воспроизвести URL") }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Play") { run { remote.playback(DlnaRemote.PlaybackAction.PLAY) } }
            RemoteButton("Pause") { run { remote.playback(DlnaRemote.PlaybackAction.PAUSE) } }
            RemoteButton("Stop") { run { remote.playback(DlnaRemote.PlaybackAction.STOP) } }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("−15s") { run { remote.playback(DlnaRemote.PlaybackAction.REWIND) } }
            RemoteButton("+15s") { run { remote.playback(DlnaRemote.PlaybackAction.FAST_FORWARD) } }
            RemoteButton(if (muted) "Включить звук" else "Без звука") { run { val next = !muted; remote.mute(next); muted = next } }
        }
        Text("Громкость ${volume.toInt()}%")
        androidx.compose.material3.Slider(volume, { volume = it }, valueRange = 0f..100f, onValueChangeFinished = { run { remote.volume(volume.toInt()) } })
    }
}

@Composable
private fun TizenControls(remote: TizenRemote, text: String, onText: (String) -> Unit, scope: kotlinx.coroutines.CoroutineScope, report: (String) -> Unit, onVoice: () -> Unit) {
    fun key(name: String) { scope.launch { runCatching { withContext(Dispatchers.IO) { remote.press(name) } }.onFailure { report(it.message ?: "Ошибка команды") } } }
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) { RemoteButton("▲") { key("KEY_UP") } }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("◀") { key("KEY_LEFT") }; RemoteButton("OK") { key("KEY_ENTER") }; RemoteButton("▶") { key("KEY_RIGHT") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) { RemoteButton("▼") { key("KEY_DOWN") } }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Back") { key("KEY_RETURN") }; RemoteButton("Home") { key("KEY_HOME") }; RemoteButton("Menu") { key("KEY_MENU") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Vol −") { key("KEY_VOLDOWN") }; RemoteButton("Mute") { key("KEY_MUTE") }; RemoteButton("Vol +") { key("KEY_VOLUP") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Ch −") { key("KEY_CHDOWN") }; RemoteButton("Info") { key("KEY_INFO") }; RemoteButton("Ch +") { key("KEY_CHUP") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("Power") { key("KEY_POWER") }; RemoteButton("Source") { key("KEY_SOURCE") }; RemoteButton("Settings") { key("KEY_SETTINGS") }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            RemoteButton("⏯") { key("KEY_PLAY_BACK") }; RemoteButton("Stop") { key("KEY_STOP") }; RemoteButton("Rew") { key("KEY_REWIND") }; RemoteButton("FF") { key("KEY_FF") }
        }
        DriverTextInput(text, onText, scope, report, onVoice) { value -> scope.launch { runCatching { withContext(Dispatchers.IO) { remote.text(value) } }.onFailure { report(it.message ?: "Ошибка текста") } } }
        PointerPad(
            onMove = { dx, dy -> scope.launch { withContext(Dispatchers.IO) { remote.move(dx, dy) } } },
            onClick = { scope.launch { withContext(Dispatchers.IO) { remote.clickPointer() } } }
        )
    }
}

@Composable
private fun DriverTextInput(text: String, onText: (String) -> Unit, scope: kotlinx.coroutines.CoroutineScope, report: (String) -> Unit, onVoice: () -> Unit, sendText: (String) -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        OutlinedTextField(text, onText, label = { Text("Ввод текста на ТВ") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(onClick = onVoice) { Text("🎙 Голос") }
            Button(onClick = { val value = text; scope.launch { runCatching { sendText(value) }.onFailure { report(it.message ?: "Ошибка отправки текста") } } }, enabled = text.isNotBlank()) { Text("Отправить") }
        }
    }
}

private data class Shortcut(val id: String, val name: String)

@Composable
private fun AppShortcuts(onLaunch: (String) -> Unit) {
    var query by remember { mutableStateOf("") }
    val shortcuts = listOf(Shortcut("youtube", "YouTube"), Shortcut("netflix", "Netflix"), Shortcut("prime", "Prime Video"), Shortcut("spotify", "Spotify"), Shortcut("browser", "Browser"), Shortcut("settings", "Settings"))
        .filter { it.name.contains(query, ignoreCase = true) }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text("Быстрый запуск приложений", style = MaterialTheme.typography.titleMedium)
        OutlinedTextField(query, { query = it }, label = { Text("Найти приложение") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            shortcuts.take(3).forEach { Button(onClick = { onLaunch(it.id) }) { Text(it.name) } }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            shortcuts.drop(3).take(3).forEach { Button(onClick = { onLaunch(it.id) }) { Text(it.name) } }
        }
    }
}

private fun webosAppId(id: String) = when (id) {
    "youtube" -> "youtube.leanback.v4"; "netflix" -> "netflix"; "prime" -> "com.amazonbs.massic"
    "spotify" -> "spotifyapp-tv"; "browser" -> "com.webos.app.browser"; "settings" -> "com.webos.app.settings"; else -> null
}
private fun tizenAppId(id: String) = when (id) {
    "youtube" -> "111299001912"; "netflix" -> "11091000000"; "prime" -> "3201512006968"
    "spotify" -> "rJmYKm7sCL.Spotify"; "browser" -> "org.tizen.browser"; "settings" -> "org.tizen.settings"; else -> null
}

@Composable
private fun RemoteButton(label: String, onClick: () -> Unit) {
    OutlinedButton(onClick = onClick, shape = CircleShape, modifier = Modifier.size(76.dp)) { Text(label) }
}

private fun send(remote: AndroidRemote?, key: AndroidRemote.RemoteKey, scope: kotlinx.coroutines.CoroutineScope, report: (String) -> Unit) {
    scope.launch { runCatching { withContext(Dispatchers.IO) { remote?.press(key) ?: error("Нет соединения") } }.onFailure { report(it.message ?: "Ошибка команды") } }
}
