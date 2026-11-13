package com.sdpong.proxiroute.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val LightColors = lightColorScheme(
    primary = Color(0xFF1F6FEB),
    onPrimary = Color.White,
    primaryContainer = Color(0xFFD6E4FF),
    onPrimaryContainer = Color(0xFF06264F),
    secondary = Color(0xFF4A5B78),
    background = Color(0xFFF7F8FA),
    surface = Color.White,
    surfaceVariant = Color(0xFFE6E9EF),
    error = Color(0xFFB3261E)
)

private val DarkColors = darkColorScheme(
    primary = Color(0xFF9CC7FF),
    onPrimary = Color(0xFF00315C),
    primaryContainer = Color(0xFF0A4B8C),
    onPrimaryContainer = Color(0xFFD6E4FF),
    secondary = Color(0xFFB6C4DA),
    background = Color(0xFF11141A),
    surface = Color(0xFF1A1E26),
    surfaceVariant = Color(0xFF2A2F39),
    error = Color(0xFFF2B8B5)
)

@Composable
fun ProxiRouteTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        content = content
    )
}
