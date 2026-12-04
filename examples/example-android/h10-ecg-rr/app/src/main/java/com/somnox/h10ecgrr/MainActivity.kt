package com.somnox.h10ecgrr

import android.Manifest
import android.content.pm.PackageManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme {
                Surface(Modifier.fillMaxSize()) { H10Screen() }
            }
        }
    }
}

private val BLE_PERMISSIONS = arrayOf(
    Manifest.permission.BLUETOOTH_SCAN,
    Manifest.permission.BLUETOOTH_CONNECT,
)

@Composable
fun H10Screen(vm: H10ViewModel = viewModel()) {
    val state by vm.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    var permissionsGranted by remember {
        mutableStateOf(BLE_PERMISSIONS.all {
            ContextCompat.checkSelfPermission(context, it) == PackageManager.PERMISSION_GRANTED
        })
    }
    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { result -> permissionsGranted = result.values.all { it } }
    var deviceIdInput by remember { mutableStateOf("") }

    Column(
        Modifier
            .safeDrawingPadding()
            .padding(16.dp)
            .verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text("Polar H10: ECG + RR", fontSize = 22.sp, fontWeight = FontWeight.Bold)
        Text("Status: ${state.status}")
        state.error?.let {
            Text(it, color = Color(0xFFB00020), modifier = Modifier.clickable { vm.clearError() })
        }

        if (!permissionsGranted) {
            Button(onClick = { permissionLauncher.launch(BLE_PERMISSIONS) }) {
                Text("Grant Bluetooth permissions")
            }
            return@Column
        }

        if (state.connectedDeviceId == null) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedTextField(
                    value = deviceIdInput,
                    onValueChange = { deviceIdInput = it },
                    label = { Text("Device ID (on the sensor)") },
                    singleLine = true,
                    modifier = Modifier.weight(1f),
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { vm.connect(deviceIdInput) }, enabled = deviceIdInput.isNotBlank()) {
                    Text("Connect")
                }
                OutlinedButton(onClick = vm::toggleSearch) {
                    Text(if (state.scanning) "Stop search" else "Search for H10")
                }
            }
            state.foundDevices.forEach { d ->
                Text(
                    "${d.name}  (RSSI ${d.rssi})  tap to connect",
                    Modifier
                        .fillMaxWidth()
                        .clickable { vm.connect(d.deviceId) }
                        .padding(vertical = 8.dp),
                )
            }
            return@Column
        }

        Text("Device: ${state.connectedDeviceId}" + (state.battery?.let { "   Battery: $it%" } ?: ""))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedButton(onClick = vm::disconnect) { Text("Disconnect") }
            Button(onClick = vm::toggleRecording, enabled = state.streaming) {
                Text(if (state.recordingDir == null) "Record to CSV" else "Stop recording")
            }
        }
        state.recordingDir?.let { Text("Recording to: $it", fontSize = 12.sp) }

        Text(
            "HR: ${state.hr ?: "-"} bpm" + when (state.contact) {
                true -> "   (skin contact OK)"
                false -> "   (NO skin contact)"
                null -> ""
            },
            fontSize = 18.sp,
        )
        Text("RR intervals (ms), newest last. Total received: ${state.rrCount}")
        Text(if (state.recentRrMs.isEmpty()) "-" else state.recentRrMs.joinToString(", "))

        Spacer(Modifier.height(4.dp))
        Text("ECG (last 5 s, µV)" + (state.ecgSampleRate?.let { "   $it Hz" } ?: "") +
                "   Samples: ${state.ecgSampleCount}")
        EcgPlot(state.ecgWindowUv)
    }
}

@Composable
private fun EcgPlot(samples: List<Int>) {
    Canvas(
        Modifier
            .fillMaxWidth()
            .height(200.dp)
            .background(Color(0xFFF4F6F8))
    ) {
        if (samples.size < 2) return@Canvas
        val min = samples.min().toFloat()
        val max = samples.max().toFloat()
        val range = (max - min).coerceAtLeast(1f)
        val dx = size.width / (130 * 5 - 1)
        val path = Path()
        samples.forEachIndexed { i, v ->
            val p = Offset(i * dx, size.height - (v - min) / range * size.height)
            if (i == 0) path.moveTo(p.x, p.y) else path.lineTo(p.x, p.y)
        }
        drawPath(path, Color(0xFFD32F2F), style = Stroke(width = 2f))
    }
}
