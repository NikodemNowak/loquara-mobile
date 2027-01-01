package io.loquara.mobile.introduction

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED

/** Calls [onReturn] whenever the phone has reached the internet again. */
fun watchConnection(context: Context, onReturn: () -> Unit) {
    val callback = object : ConnectivityManager.NetworkCallback() {
        private var isConnected = false

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            val isValid = capabilities.hasCapability(NET_CAPABILITY_VALIDATED)
            if (isValid && !isConnected) onReturn()
            isConnected = isValid
        }

        override fun onLost(network: Network) {
            isConnected = false
        }
    }
    context.getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(callback)
}
