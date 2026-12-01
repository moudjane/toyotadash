package com.moudjane.toyotadash.car

import androidx.car.app.AppManager
import androidx.car.app.CarContext
import androidx.car.app.Screen
import androidx.car.app.model.Action
import androidx.car.app.model.ActionStrip
import androidx.car.app.model.Template
import androidx.car.app.navigation.model.NavigationTemplate
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import com.moudjane.toyotadash.data.bluetooth.BluetoothRepository

/**
 * The single Android Auto screen: a [NavigationTemplate] whose map surface we take over to
 * draw the cockpit ([CockpitRenderer]). NavigationTemplate is the only template that hands the
 * app a drawable surface, so it is what makes a custom cockpit possible on Android Auto.
 */
class CockpitScreen(carContext: CarContext) : Screen(carContext), DefaultLifecycleObserver {

    private val renderer = CockpitRenderer(carContext)

    init {
        lifecycle.addObserver(this)
    }

    override fun onCreate(owner: LifecycleOwner) {
        carContext.getCarService(AppManager::class.java).setSurfaceCallback(renderer)
        // Only spin up the live-OBD foreground service when a dongle is actually remembered
        // (so the phone has, at some point, been set up to read it). With no dongle we just run
        // the demo directly — the proven path — and never risk a foreground-service failure.
        val hasDongle = runCatching {
            BluetoothRepository(carContext).lastDevice() != null
        }.getOrDefault(false)
        if (hasDongle) {
            try {
                DashService.start(carContext)
            } catch (e: Exception) {
                DashHub.startDemoIfIdle()
            }
        } else {
            DashHub.startDemoIfIdle()
        }
        renderer.start()
    }

    override fun onDestroy(owner: LifecycleOwner) {
        renderer.stop()
        DashService.stop(carContext)
    }

    override fun onGetTemplate(): Template {
        val actionStrip = ActionStrip.Builder()
            .addAction(
                Action.Builder()
                    .setTitle("DÉMO")
                    .setOnClickListener { DashHub.startDemo() }
                    .build()
            )
            .build()
        return NavigationTemplate.Builder()
            .setActionStrip(actionStrip)
            .build()
    }
}
