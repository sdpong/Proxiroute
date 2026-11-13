package com.sdpong.proxiroute.probe

import android.util.Log

/**
 * The probe says what it found in two places.
 *
 * The window is for the person in front of the screen. The log is for the
 * person at a computer: the report that comes out of the phone is easier to
 * trust when the same numbers can be watched while they happen.
 */
object ProbeLog {

    const val TAG = "ProxiRouteProbe"

    fun i(message: String) {
        Log.i(TAG, message)
    }

    fun e(message: String, failure: Throwable? = null) {
        if (failure != null) {
            Log.e(TAG, message, failure)
        } else {
            Log.e(TAG, message)
        }
    }
}
