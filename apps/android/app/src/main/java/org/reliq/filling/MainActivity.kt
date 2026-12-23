package org.reliq.filling

import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue

class MainActivity : ComponentActivity(), DisplayManager.DisplayListener {
    private val app get() = application as FillingApplication
    private var rotation by mutableIntStateOf(0)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val bars = SystemBarStyle.light(android.graphics.Color.TRANSPARENT, 0x66000000)
        enableEdgeToEdge(bars, bars)
        updateRotation()
        setContent { Filling(app.model, rotation) }
    }

    override fun onStart() {
        super.onStart()
        getSystemService(DisplayManager::class.java).registerDisplayListener(this, null)
        updateRotation()
        app.games.activity = this
    }

    override fun onResume() {
        super.onResume()
        app.games.signIn()
    }

    override fun onStop() {
        getSystemService(DisplayManager::class.java).unregisterDisplayListener(this)
        if (app.games.activity === this) app.games.activity = null
        app.model.save()
        super.onStop()
    }

    @Suppress("DEPRECATION")
    private fun updateRotation() {
        rotation = if (Build.VERSION.SDK_INT >= 30) display!!.rotation else windowManager.defaultDisplay.rotation
    }

    override fun onDisplayChanged(displayId: Int) = updateRotation()
    override fun onDisplayAdded(displayId: Int) = Unit
    override fun onDisplayRemoved(displayId: Int) = Unit
}
