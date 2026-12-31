package com.example.emberchat

import android.content.Context
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine =
        WorldRuntime.engine(context)

    override fun shouldDestroyEngineWithHost() = false

    override fun onStart() {
        super.onStart()
        WorldRuntime.foreground(true)
    }

    override fun onStop() {
        WorldRuntime.foreground(false)
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        WorldRuntime.consume(this, intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        WorldRuntime.consume(this, intent)
    }
}
