package com.somnox.h10ecgrr

import android.app.Application
import android.util.Log
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.polar.sdk.api.PolarBleApi
import com.polar.sdk.api.PolarBleApi.PolarBleSdkFeature
import com.polar.sdk.api.PolarBleApiCallback
import com.polar.sdk.api.PolarBleApiDefaultImpl
import com.polar.sdk.api.PolarBleDisconnectInfo
import com.polar.androidcommunications.api.ble.model.DisInfo
import com.polar.sdk.api.model.EcgSample
import com.polar.sdk.api.model.PolarHealthThermometerData
import com.polar.sdk.api.model.PolarDeviceInfo
import com.polar.sdk.api.model.PolarEcgData
import com.polar.sdk.api.model.PolarHrData
import com.polar.sdk.api.model.PolarSensorSetting
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.catch
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class UiState(
    val status: String = "Idle",
    val scanning: Boolean = false,
    val foundDevices: List<PolarDeviceInfo> = emptyList(),
    val connectedDeviceId: String? = null,
    val streaming: Boolean = false,
    val battery: Int? = null,
    val hr: Int? = null,
    val contact: Boolean? = null,
    val recentRrMs: List<Int> = emptyList(),
    val ecgWindowUv: List<Int> = emptyList(),
    val ecgSampleRate: Int? = null,
    val ecgSampleCount: Long = 0,
    val rrCount: Long = 0,
    val recordingDir: String? = null,
    val error: String? = null,
)

/**
 * Owns the single PolarBleApi instance for the app and streams ECG (PMD service)
 * and HR + RR intervals (standard BLE Heart Rate service) from a Polar H10.
 */
class H10ViewModel(app: Application) : AndroidViewModel(app) {

    private companion object {
        const val TAG = "H10EcgRr"
        const val ECG_WINDOW_SAMPLES = 130 * 5   // 5 s at 130 Hz
        const val RR_HISTORY = 20
        val REQUIRED_FEATURES = setOf(
            PolarBleSdkFeature.FEATURE_HR,
            PolarBleSdkFeature.FEATURE_POLAR_ONLINE_STREAMING,
        )
    }

    private val api: PolarBleApi = PolarBleApiDefaultImpl.defaultImplementation(
        app,
        REQUIRED_FEATURES + PolarBleSdkFeature.FEATURE_BATTERY_INFO,
    )

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()

    private val readyFeatures = mutableSetOf<PolarBleSdkFeature>()
    private val ecgWindow = ArrayDeque<Int>(ECG_WINDOW_SAMPLES)
    private var searchJob: Job? = null
    private var streamJob: Job? = null
    private var recorder: CsvRecorder? = null

    init {
        api.setApiCallback(object : PolarBleApiCallback() {
            override fun deviceConnecting(polarDeviceInfo: PolarDeviceInfo) = onMain {
                _state.update { it.copy(status = "Connecting to ${polarDeviceInfo.deviceId}...") }
            }

            override fun deviceConnected(polarDeviceInfo: PolarDeviceInfo) = onMain {
                readyFeatures.clear()
                _state.update {
                    it.copy(
                        status = "Connected, waiting for features...",
                        connectedDeviceId = polarDeviceInfo.deviceId,
                        error = null,
                    )
                }
            }

            override fun deviceDisconnected(polarDeviceInfo: PolarDeviceInfo, info: PolarBleDisconnectInfo) = onMain {
                streamJob?.cancel()
                streamJob = null
                readyFeatures.clear()
                _state.update {
                    it.copy(status = "Disconnected", connectedDeviceId = null, streaming = false, hr = null, contact = null)
                }
            }

            override fun bleSdkFeatureReady(identifier: String, feature: PolarBleSdkFeature) = onMain {
                Log.d(TAG, "Feature ready: $feature")
                readyFeatures += feature
                // Never call a feature API before it is ready: start only once both are ready.
                if (readyFeatures.containsAll(REQUIRED_FEATURES) && streamJob == null) {
                    startStreams(identifier)
                }
            }

            override fun batteryLevelReceived(identifier: String, level: Int) = onMain {
                _state.update { it.copy(battery = level) }
            }

            // Not used here, but abstract in the SDK base class.
            override fun disInformationReceived(identifier: String, disInfo: DisInfo) {}
            override fun htsNotificationReceived(identifier: String, data: PolarHealthThermometerData) {}
        })
    }

    private fun onMain(block: () -> Unit) {
        viewModelScope.launch(Dispatchers.Main) { block() }
    }

    fun toggleSearch() {
        if (searchJob != null) {
            stopSearch()
            return
        }
        _state.update { it.copy(scanning = true, foundDevices = emptyList(), error = null) }
        searchJob = viewModelScope.launch {
            try {
                api.searchForDevice("Polar H10")
                    .catch { e -> _state.update { it.copy(error = "Search failed: ${e.message}") } }
                    .collect { device ->
                        _state.update { s ->
                            if (s.foundDevices.any { it.deviceId == device.deviceId }) s
                            else s.copy(foundDevices = s.foundDevices + device)
                        }
                    }
            } finally {
                _state.update { it.copy(scanning = false) }
                searchJob = null
            }
        }
    }

    private fun stopSearch() {
        searchJob?.cancel()
        searchJob = null
        _state.update { it.copy(scanning = false) }
    }

    fun connect(deviceId: String) {
        stopSearch()
        try {
            api.connectToDevice(deviceId.trim())
        } catch (e: Exception) {
            _state.update { it.copy(error = "Connect failed: ${e.message}") }
        }
    }

    fun disconnect() {
        val id = _state.value.connectedDeviceId ?: return
        streamJob?.cancel()
        streamJob = null
        try {
            api.disconnectFromDevice(id)
        } catch (e: Exception) {
            _state.update { it.copy(error = "Disconnect failed: ${e.message}") }
        }
    }

    private fun startStreams(deviceId: String) {
        streamJob = viewModelScope.launch {
            try {
                // H10 ECG: 130 Hz, values in microvolts. Ask the device what it offers right now.
                val ecgSettings = api.requestStreamSettings(deviceId, PolarBleApi.PolarDeviceDataType.ECG).maxSettings()
                val sampleRate = ecgSettings.settings[PolarSensorSetting.SettingType.SAMPLE_RATE]?.firstOrNull()
                _state.update { it.copy(status = "Streaming", streaming = true, ecgSampleRate = sampleRate) }

                launch(Dispatchers.IO) {
                    api.startEcgStreaming(deviceId, ecgSettings)
                        .catch { e -> reportStreamError("ECG", e) }
                        .collect(::handleEcg)
                }
                launch(Dispatchers.IO) {
                    api.startHrStreaming(deviceId)
                        .catch { e -> reportStreamError("HR/RR", e) }
                        .collect(::handleHr)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                reportStreamError("ECG settings", e)
            }
        }
        streamJob?.invokeOnCompletion {
            _state.update { it.copy(streaming = false) }
        }
    }

    private fun reportStreamError(stream: String, e: Throwable) {
        Log.e(TAG, "$stream stream error", e)
        _state.update { it.copy(error = "$stream: ${e::class.simpleName} ${e.message ?: ""}".trim()) }
    }

    private fun handleEcg(data: PolarEcgData) {
        val window: List<Int>
        synchronized(ecgWindow) {
            for (sample in data.samples) {
                if (sample !is EcgSample) continue
                if (ecgWindow.size == ECG_WINDOW_SAMPLES) ecgWindow.removeFirst()
                ecgWindow.addLast(sample.voltage)
            }
            window = ecgWindow.toList()
        }
        recorder?.writeEcg(data)
        _state.update { it.copy(ecgWindowUv = window, ecgSampleCount = it.ecgSampleCount + data.samples.size) }
    }

    private fun handleHr(data: PolarHrData) {
        for (sample in data.samples) {
            recorder?.writeHr(sample)
            _state.update { s ->
                s.copy(
                    hr = sample.hr,
                    contact = if (sample.contactStatusSupported) sample.contactStatus else null,
                    recentRrMs = (s.recentRrMs + sample.rrsMs).takeLast(RR_HISTORY),
                    rrCount = s.rrCount + sample.rrsMs.size,
                )
            }
        }
    }

    fun toggleRecording() {
        val current = recorder
        if (current != null) {
            recorder = null
            viewModelScope.launch(Dispatchers.IO) { current.close() }
            _state.update { it.copy(recordingDir = null) }
            return
        }
        try {
            val newRecorder = CsvRecorder.create(getApplication())
            recorder = newRecorder
            _state.update { it.copy(recordingDir = newRecorder.dir.absolutePath, error = null) }
        } catch (e: Exception) {
            _state.update { it.copy(error = "Could not start recording: ${e.message}") }
        }
    }

    fun clearError() = _state.update { it.copy(error = null) }

    override fun onCleared() {
        recorder?.close()
        recorder = null
        api.shutDown()
        super.onCleared()
    }
}
