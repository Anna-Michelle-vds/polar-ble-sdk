package com.somnox.h10ecgrr

import android.content.Context
import com.polar.sdk.api.model.EcgSample
import com.polar.sdk.api.model.PolarEcgData
import com.polar.sdk.api.model.PolarHrData
import java.io.BufferedWriter
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Writes ECG and HR/RR data to two CSV files in the app's external files folder:
 * Android/data/com.somnox.h10ecgrr/files/h10_<date>/ecg.csv and rr.csv
 *
 * ECG timestamps are the sensor's own clock in nanoseconds since 2000-01-01 (Polar epoch).
 * RR rows are stamped with the phone clock on arrival, since the HR service carries no timestamp.
 */
class CsvRecorder private constructor(val dir: File) {

    private val ecg: BufferedWriter = File(dir, "ecg.csv").bufferedWriter().apply {
        write("phone_time_ms,sensor_timestamp_ns,ecg_uV\n")
    }
    private val rr: BufferedWriter = File(dir, "rr.csv").bufferedWriter().apply {
        write("phone_time_ms,hr_bpm,rr_ms,skin_contact\n")
    }
    private var closed = false

    @Synchronized
    fun writeEcg(data: PolarEcgData) {
        if (closed) return
        val now = System.currentTimeMillis()
        for (s in data.samples) {
            if (s is EcgSample) ecg.write("$now,${s.timeStamp},${s.voltage}\n")
        }
    }

    @Synchronized
    fun writeHr(sample: PolarHrData.PolarHrSample) {
        if (closed) return
        val now = System.currentTimeMillis()
        val contact = if (sample.contactStatusSupported) sample.contactStatus.toString() else ""
        if (sample.rrsMs.isEmpty()) {
            rr.write("$now,${sample.hr},,$contact\n")
        } else {
            for (rrMs in sample.rrsMs) rr.write("$now,${sample.hr},$rrMs,$contact\n")
        }
    }

    @Synchronized
    fun close() {
        if (closed) return
        closed = true
        ecg.close()
        rr.close()
    }

    companion object {
        fun create(context: Context): CsvRecorder {
            val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
            val root = context.getExternalFilesDir(null) ?: context.filesDir
            val dir = File(root, "h10_$stamp").apply { mkdirs() }
            return CsvRecorder(dir)
        }
    }
}
