package org.reliq.filling

import android.content.ContentResolver
import android.net.Uri
import android.os.SystemClock
import android.util.AtomicFile
import uniffi.filling_native.ClockSample
import uniffi.filling_native.FillingException
import uniffi.filling_native.Session
import uniffi.filling_native.SessionInterface
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

internal fun now() = ClockSample(System.currentTimeMillis(), SystemClock.elapsedRealtime().toULong())

internal class Storage(directory: File) {
    private val file = AtomicFile(File(directory, "autosave"))

    fun load(): SessionInterface {
        try {
            return Session.restore(file.readFully().decodeToString(), now())
        } catch (_: FileNotFoundException) {
        } catch (e: Exception) {
            if (e !is IOException && e !is FillingException) throw e
            // Keep a game this version cannot open instead of saving over it.
            file.baseFile.renameTo(File(file.baseFile.path + ".unreadable"))
        }
        return Session(presets[1], seed())
    }

    fun write(text: String) {
        val stream = file.startWrite()
        try {
            stream.write(text.encodeToByteArray())
            file.finishWrite(stream)
        } catch (e: IOException) {
            file.failWrite(stream)
            throw e
        }
    }
}

internal fun ContentResolver.readDocument(uri: Uri): ByteArray {
    val stream = openInputStream(uri) ?: throw IOException("Cannot open the selected file.")
    return stream.use {
        // Keep room for the byte array and the copies across the native boundary.
        val limit = Runtime.getRuntime().maxMemory() / 8
        val bytes = ByteArrayOutputStream()
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        while (true) {
            val count = it.read(buffer)
            if (count < 0) break
            if (bytes.size() + count > limit) throw IOException("Save file is too large")
            bytes.write(buffer, 0, count)
        }
        bytes.toByteArray()
    }
}

internal fun ContentResolver.writeDocument(uri: Uri, bytes: ByteArray) {
    val stream = openOutputStream(uri, "wt") ?: throw IOException("Cannot write to the selected file.")
    stream.use { it.write(bytes) }
}
