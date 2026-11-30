package com.agygo.agy_go

import android.content.Intent
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val methodChannelName = "com.agygo.agy_go/methods"
    private val eventChannelName = "com.agygo.agy_go/events"

    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    @Volatile private var activeProcess: Process? = null

    private fun binFile(): File = File(filesDir, "bin/agy")
    private fun glibcDir(): File = File(filesDir, "glibc")
    private fun ldLinuxFile(): File = File(glibcDir(), "ld-linux-aarch64.so.1")
    private fun certFile(): File = File(filesDir, "tls/cert.pem")
    private fun appDataDir(): File = File(filesDir, ".gemini/antigravity-cli")
    private fun tokenFile(): File = File(appDataDir(), "antigravity-oauth-token")

    private fun ensureGlibc() {
        val cert = certFile()
        if (!cert.exists()) {
            cert.parentFile?.mkdirs()
            assets.open("tls/cert.pem").use { input ->
                cert.outputStream().use { output -> input.copyTo(output) }
            }
        }
        val dir = glibcDir()
        val ld = ldLinuxFile()
        if (ld.exists() && ld.canExecute()) return
        dir.mkdirs()
        val files = assets.list("glibc") ?: return
        for (name in files) {
            val out = File(dir, name)
            assets.open("glibc/$name").use { input ->
                out.outputStream().use { output -> input.copyTo(output) }
            }
            out.setReadable(true, true)
            if (name == "ld-linux-aarch64.so.1") {
                out.setExecutable(true, true)
            }
        }
    }

    private fun buildAgyCmd(args: List<String>): MutableList<String> {
        ensureGlibc()
        val cmd = mutableListOf(
            ldLinuxFile().absolutePath,
            "--library-path", glibcDir().absolutePath,
            binFile().absolutePath
        )
        cmd.addAll(args)
        return cmd
    }

    private fun buildEnv(pb: ProcessBuilder) {
        val env = pb.environment()
        env["HOME"] = filesDir.absolutePath
        env["TMPDIR"] = cacheDir.absolutePath
        env["ANTIGRAVITY_APP_DATA_DIR"] = appDataDir().absolutePath
        env["LD_LIBRARY_PATH"] = glibcDir().absolutePath
        env["GODEBUG"] = "netdns=cgo"
        env["SSL_CERT_FILE"] = certFile().absolutePath
        env["SSL_CERT_DIR"] = "/system/etc/security/cacerts"
        env["PATH"] = "${File(filesDir, "bin").absolutePath}:/system/bin:/system/xbin"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, eventChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, methodChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "checkStatus" -> {
                        val bin = binFile()
                        val token = tokenFile()
                        val defaultWs = Environment.getExternalStorageDirectory().absolutePath
                        result.success(
                            mapOf(
                                "hasBinary" to (bin.exists() && bin.canExecute()),
                                "hasToken" to (token.exists() && token.length() > 0),
                                "homeDir" to filesDir.absolutePath,
                                "defaultWorkspace" to defaultWs
                            )
                        )
                    }

                    "importBinary" -> {
                        val srcPath = call.argument<String>("path")
                        if (srcPath.isNullOrBlank()) {
                            result.error("ARG", "Missing path", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            try {
                                val src = File(srcPath)
                                val dst = binFile()
                                dst.parentFile?.mkdirs()
                                src.inputStream().use { input ->
                                    dst.outputStream().use { output -> input.copyTo(output) }
                                }
                                dst.setExecutable(true, true)
                                mainHandler.post { result.success(true) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("IO", e.message, null) }
                            }
                        }
                    }

                    "importToken" -> {
                        val srcPath = call.argument<String>("path")
                        if (srcPath.isNullOrBlank()) {
                            result.error("ARG", "Missing path", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            try {
                                val src = File(srcPath)
                                val dst = tokenFile()
                                dst.parentFile?.mkdirs()
                                src.inputStream().use { input ->
                                    dst.outputStream().use { output -> input.copyTo(output) }
                                }
                                dst.setReadable(true, true)
                                dst.setWritable(true, true)
                                mainHandler.post { result.success(true) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("IO", e.message, null) }
                            }
                        }
                    }

                    "runOnce" -> {
                        val args = call.argument<List<String>>("args") ?: emptyList()
                        val cwd = call.argument<String>("cwd") ?: filesDir.absolutePath
                        executor.execute {
                            try {
                                val cmd = buildAgyCmd(args)
                                val pb = ProcessBuilder(cmd)
                                pb.directory(File(cwd))
                                pb.redirectErrorStream(true)
                                buildEnv(pb)
                                val proc = pb.start()
                                val output = BufferedReader(InputStreamReader(proc.inputStream)).readText()
                                val code = proc.waitFor()
                                mainHandler.post {
                                    result.success(mapOf("exitCode" to code, "output" to output))
                                }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("EXEC", e.message, null) }
                            }
                        }
                    }

                    "startTurn" -> {
                        val prompt = call.argument<String>("prompt") ?: ""
                        val cwd = call.argument<String>("cwd") ?: filesDir.absolutePath
                        val model = call.argument<String>("model")
                        val effort = call.argument<String>("effort")
                        val mode = call.argument<String>("mode") ?: "auto"
                        val conversationId = call.argument<String>("conversationId")
                        val skipPermissions = call.argument<Boolean>("skipPermissions") ?: false

                        activeProcess?.destroyForcibly()
                        startServiceWithStatus("Memproses: ${prompt.take(40)}")

                        executor.execute {
                            try {
                                val cmd = buildAgyCmd(
                                    listOf(
                                        "-p", prompt,
                                        "--output-format", "stream-json",
                                        "--mode", mode
                                    )
                                )
                                if (!model.isNullOrBlank()) {
                                    cmd.addAll(listOf("--model", model))
                                }
                                if (!effort.isNullOrBlank() && effort != "auto") {
                                    cmd.addAll(listOf("--effort", effort))
                                }
                                if (!conversationId.isNullOrBlank()) {
                                    cmd.addAll(listOf("--conversation", conversationId))
                                }
                                if (skipPermissions) {
                                    cmd.add("--dangerously-skip-permissions")
                                }

                                val pb = ProcessBuilder(cmd)
                                pb.directory(File(cwd))
                                pb.redirectErrorStream(false)
                                buildEnv(pb)

                                val proc = pb.start()
                                proc.outputStream.close()
                                activeProcess = proc

                                // Stream stderr in a separate thread so stdout never deadlocks
                                executor.execute {
                                    BufferedReader(InputStreamReader(proc.errorStream)).use { errReader ->
                                        var line: String?
                                        while (errReader.readLine().also { line = it } != null) {
                                            emitEvent("stderr", line!!)
                                        }
                                    }
                                }

                                BufferedReader(InputStreamReader(proc.inputStream)).use { outReader ->
                                    var line: String?
                                    while (outReader.readLine().also { line = it } != null) {
                                        emitEvent("stdout", line!!)
                                    }
                                }

                                val exitCode = proc.waitFor()
                                if (activeProcess === proc) {
                                    activeProcess = null
                                    stopForegroundService()
                                    emitEvent("done", exitCode.toString())
                                }
                            } catch (e: Exception) {
                                if (activeProcess != null) {
                                    activeProcess = null
                                    stopForegroundService()
                                }
                                emitEvent("error", e.message ?: "Unknown error")
                            }
                        }
                        result.success(true)
                    }

                    "stopTurn" -> {
                        activeProcess?.destroyForcibly()
                        activeProcess = null
                        stopForegroundService()
                        emitEvent("done", "stopped")
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun emitEvent(type: String, data: String) {
        mainHandler.post {
            eventSink?.success(mapOf("type" to type, "data" to data))
        }
    }

    private fun startServiceWithStatus(status: String) {
        val intent = Intent(this, AgyForegroundService::class.java).putExtra("status", status)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
    }

    private fun stopForegroundService() {
        stopService(Intent(this, AgyForegroundService::class.java))
    }
}
