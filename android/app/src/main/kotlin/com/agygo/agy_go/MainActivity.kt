package com.agygo.agy_go

import android.content.Intent
import android.net.Uri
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
import java.io.InputStream
import java.io.InputStreamReader
import java.io.PushbackInputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.zip.GZIPInputStream

class MainActivity : FlutterActivity() {
    private val methodChannelName = "com.agygo.agy_go/methods"
    private val eventChannelName = "com.agygo.agy_go/events"

    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    @Volatile private var activeProcess: Process? = null
    @Volatile private var loginProcess: Process? = null
    private var pendingShare: String? = null

    private fun binFile(): File = File(filesDir, "bin/agy")
    private fun toolsDir(): File = File(filesDir, "tools")
    private fun glibcDir(): File = File(filesDir, "glibc")
    private fun ldLinuxFile(): File = File(glibcDir(), "ld-linux-aarch64.so.1")
    private fun certFile(): File = File(filesDir, "tls/cert.pem")
    private fun appDataDir(): File = File(filesDir, ".gemini/antigravity-cli")
    private fun tokenFile(): File = File(appDataDir(), "antigravity-oauth-token")

    private fun ensureGlibc() {
        val bashFile = File(filesDir, "bin/bash")
        if (!bashFile.exists()) {
            bashFile.parentFile?.mkdirs()
            // ponytail: agy's run_command shells out to `bash`; Android ships mksh only.
            // Use a real bash if the ROM has one, else fall back to /system/bin/sh.
            bashFile.writeText(
                "#!/system/bin/sh\n" +
                    "for b in /system/bin/bash /system/xbin/bash /vendor/bin/bash; do\n" +
                    "  [ -x \"\$b\" ] && exec \"\$b\" \"\$@\"\n" +
                    "done\n" +
                    "exec /system/bin/sh \"\$@\"\n"
            )
            bashFile.setExecutable(true, true)
        }
        val cert = certFile()
        if (!cert.exists()) {
            cert.parentFile?.mkdirs()
            assets.open("tls/cert.pem").use { input ->
                cert.outputStream().use { output -> input.copyTo(output) }
            }
        }
        val etcDir = File(filesDir, "glibc_e")
        if (!etcDir.exists()) {
            etcDir.mkdirs()
            File(etcDir, "hosts").writeText("127.0.0.1 localhost\n::1 localhost\n")
            File(etcDir, "resolv.conf").writeText("nameserver 8.8.8.8\nnameserver 1.1.1.1\n")
            File(etcDir, "nsswitch.conf").writeText("hosts: files dns\n")
        }
        val dir = glibcDir()
        val ld = ldLinuxFile()
        val marker = File(dir, ".v3")
        if (marker.exists() && ld.exists() && ld.canExecute()) return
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
        marker.writeText("ok")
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

        pendingShare = extractShare(intent)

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
                                "defaultWorkspace" to defaultWs,
                                "tools" to listOfNotNull(
                                    if (File(filesDir, "bin/node").exists()) "node" else null,
                                    if (File(filesDir, "bin/python3").exists()) "python" else null
                                )
                            )
                        )
                    }

                    "getInitialShare" -> {
                        val share = pendingShare
                        pendingShare = null
                        result.success(share)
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
                                // Accept both a raw binary and a .gz (detect by magic
                                // bytes, not the filename), matching the Download flow.
                                src.inputStream().use { raw ->
                                    val pb = PushbackInputStream(raw, 2)
                                    val magic = ByteArray(2)
                                    val n = pb.read(magic)
                                    if (n > 0) pb.unread(magic, 0, n)
                                    val isGz = n == 2 &&
                                        magic[0] == 0x1f.toByte() && magic[1] == 0x8b.toByte()
                                    val input: InputStream = if (isGz) GZIPInputStream(pb) else pb
                                    input.use { inp ->
                                        dst.outputStream().use { output -> inp.copyTo(output) }
                                    }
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
                        val rawCwd = call.argument<String>("cwd") ?: filesDir.absolutePath
                        val workDir = File(rawCwd).let { if (it.exists() && it.isDirectory) it else filesDir }
                        executor.execute {
                            try {
                                val cmd = buildAgyCmd(args)
                                val pb = ProcessBuilder(cmd)
                                pb.directory(workDir)
                                pb.redirectErrorStream(true)
                                buildEnv(pb)
                                val proc = pb.start()
                                proc.outputStream.close()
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
                                        "--mode", mode,
                                        "--add-dir", cacheDir.absolutePath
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
                                val workDir = File(cwd).let { if (it.exists() && it.isDirectory) it else filesDir }
                                pb.directory(workDir)
                                pb.redirectErrorStream(false)
                                buildEnv(pb)

                                val proc = pb.start()
                                proc.outputStream.close()
                                activeProcess = proc

                                // Stream stderr in a separate thread so stdout never deadlocks
                                executor.execute {
                                    try {
                                        BufferedReader(InputStreamReader(proc.errorStream)).use { errReader ->
                                            var line: String?
                                            while (errReader.readLine().also { line = it } != null) {
                                                emitEvent("stderr", line!!)
                                            }
                                        }
                                    } catch (_: Exception) {
                                        // pipe closes abruptly when the process is killed (stopTurn)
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
                                    AgyForegroundService.notifyDone(this, "Selesai (exit $exitCode)")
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

                    "startLogin" -> {
                        loginProcess?.destroyForcibly()
                        executor.execute {
                            try {
                                val pb = ProcessBuilder(buildAgyCmd(listOf("-p", "hi")))
                                pb.directory(filesDir)
                                pb.redirectErrorStream(true)
                                buildEnv(pb)
                                val proc = pb.start()
                                loginProcess = proc
                                var urlSent = false
                                BufferedReader(InputStreamReader(proc.inputStream)).use { reader ->
                                    var line: String?
                                    while (reader.readLine().also { line = it } != null) {
                                        val trimmed = line!!.trim()
                                        if (!urlSent && trimmed.startsWith("https://accounts.google.com/")) {
                                            urlSent = true
                                            emitEvent("auth_url", trimmed)
                                            mainHandler.post {
                                                try {
                                                    startActivity(
                                                        Intent(Intent.ACTION_VIEW, Uri.parse(trimmed))
                                                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                                    )
                                                } catch (_: Exception) {}
                                            }
                                        }
                                        emitEvent("auth_log", trimmed)
                                    }
                                }
                                proc.waitFor()
                                loginProcess = null
                                val ok = tokenFile().exists() && tokenFile().length() > 0
                                emitEvent("auth_done", if (ok) "ok" else "failed")
                            } catch (e: Exception) {
                                loginProcess = null
                                emitEvent("auth_done", "error:${e.message}")
                            }
                        }
                        result.success(true)
                    }

                    "submitAuthCode" -> {
                        val code = call.argument<String>("code") ?: ""
                        executor.execute {
                            try {
                                loginProcess?.outputStream?.apply {
                                    write("$code\n".toByteArray())
                                    flush()
                                }
                                mainHandler.post { result.success(true) }
                            } catch (e: Exception) {
                                mainHandler.post { result.error("AUTH", e.message, null) }
                            }
                        }
                    }

                    "downloadBinary" -> {
                        val urlStr = call.argument<String>("url") ?: ""
                        if (urlStr.isBlank()) {
                            result.error("ARG", "Missing url", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            var conn: HttpURLConnection? = null
                            try {
                                val finalConn = followRedirects(urlStr)
                                conn = finalConn
                                if (finalConn.responseCode !in 200..299) {
                                    emitEvent("dl_done", "error:HTTP ${finalConn.responseCode}")
                                    return@execute
                                }
                                val total = finalConn.contentLengthLong
                                val tmp = File(cacheDir, "agy.dl")
                                val rawIn: InputStream = finalConn.inputStream
                                val buf = ByteArray(32768)
                                var downloaded = 0L
                                var lastPct = -1

                                val countingIn = object : InputStream() {
                                    override fun read(): Int {
                                        val r = rawIn.read()
                                        if (r != -1) downloaded++
                                        return r
                                    }

                                    override fun read(b: ByteArray, off: Int, len: Int): Int {
                                        val n = rawIn.read(b, off, len)
                                        if (n > 0) {
                                            downloaded += n
                                            if (total > 0) {
                                                val pct = ((downloaded * 100) / total).toInt().coerceIn(0, 100)
                                                if (pct != lastPct) {
                                                    lastPct = pct
                                                    emitEvent("dl_progress", pct.toString())
                                                }
                                            }
                                        }
                                        return n
                                    }

                                    override fun close() = rawIn.close()
                                }

                                // Detect gzip by magic bytes (0x1f 0x8b), not the URL, so it works through redirects/query strings.
                                val pushback = PushbackInputStream(countingIn, 2)
                                val magic = ByteArray(2)
                                val peeked = pushback.read(magic)
                                if (peeked > 0) pushback.unread(magic, 0, peeked)
                                val isGz = peeked == 2 && magic[0] == 0x1f.toByte() && magic[1] == 0x8b.toByte()
                                val streamIn: InputStream = if (isGz) GZIPInputStream(pushback) else pushback
                                streamIn.use { input ->
                                    tmp.outputStream().use { output ->
                                        var n: Int
                                        while (input.read(buf).also { n = it } != -1) {
                                            output.write(buf, 0, n)
                                        }
                                    }
                                }
                                val dst = binFile()
                                dst.parentFile?.mkdirs()
                                if (dst.exists()) dst.delete()
                                if (!tmp.renameTo(dst)) {
                                    tmp.copyTo(dst, overwrite = true)
                                    tmp.delete()
                                }
                                dst.setExecutable(true, true)
                                emitEvent("dl_done", "ok")
                            } catch (e: Exception) {
                                emitEvent("dl_done", "error:${e.message}")
                            } finally {
                                conn?.disconnect()
                            }
                        }
                        result.success(true)
                    }

                    "installTool" -> {
                        val tool = call.argument<String>("tool") ?: ""
                        val urlStr = call.argument<String>("url") ?: ""
                        val entry = call.argument<String>("entry") ?: tool
                        if (tool.isBlank() || urlStr.isBlank()) {
                            result.error("ARG", "Missing tool/url", null)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            var conn: HttpURLConnection? = null
                            try {
                                ensureGlibc()
                                val dest = File(toolsDir(), tool)
                                if (dest.exists()) dest.deleteRecursively()
                                dest.mkdirs()
                                val tmp = File(cacheDir, "$tool.tar.gz")

                                val finalConn = followRedirects(urlStr)
                                conn = finalConn
                                if (finalConn.responseCode !in 200..299) {
                                    emitEvent("tool_done", "error:HTTP ${finalConn.responseCode}")
                                    return@execute
                                }
                                val total = finalConn.contentLengthLong
                                finalConn.inputStream.use { input ->
                                    tmp.outputStream().use { output ->
                                        val buf = ByteArray(32768)
                                        var downloaded = 0L
                                        var lastPct = -1
                                        var n: Int
                                        while (input.read(buf).also { n = it } != -1) {
                                            output.write(buf, 0, n)
                                            downloaded += n
                                            if (total > 0) {
                                                val pct = ((downloaded * 100) / total).toInt().coerceIn(0, 100)
                                                if (pct != lastPct) {
                                                    lastPct = pct
                                                    emitEvent("tool_progress", pct.toString())
                                                }
                                            }
                                        }
                                    }
                                }

                                // Extract with the ROM's toybox tar (Bionic binary) — no glibc env.
                                val proc = ProcessBuilder(
                                    "/system/bin/tar", "xzf", tmp.absolutePath,
                                    "-C", dest.absolutePath, "--strip-components=1"
                                ).redirectErrorStream(true).start()
                                val log = proc.inputStream.bufferedReader().readText()
                                val code = proc.waitFor()
                                tmp.delete()
                                if (code != 0) {
                                    emitEvent("tool_done", "error:tar exit $code $log")
                                    return@execute
                                }
                                val target = File(dest, "bin/$entry")
                                if (!target.exists()) {
                                    emitEvent("tool_done", "error:missing bin/$entry")
                                    return@execute
                                }
                                // Wrapper so the tool runs through the bundled glibc loader
                                // and lands on PATH (filesDir/bin) for agy's run_command.
                                val wrapper = File(filesDir, "bin/$entry")
                                wrapper.parentFile?.mkdirs()
                                wrapper.writeText(
                                    "#!/system/bin/sh\n" +
                                        "exec \"${ldLinuxFile().absolutePath}\" --library-path " +
                                        "\"${glibcDir().absolutePath}\" \"${target.absolutePath}\" \"\$@\"\n"
                                )
                                wrapper.setExecutable(true, true)
                                emitEvent("tool_done", "ok:$tool")
                            } catch (e: Exception) {
                                emitEvent("tool_done", "error:${e.message}")
                            } finally {
                                conn?.disconnect()
                            }
                        }
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun followRedirects(urlStr: String): HttpURLConnection {
        var currentUrl = urlStr
        var redirects = 0
        while (true) {
            val c = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = 15000
                readTimeout = 30000
            }
            if (c.responseCode in listOf(301, 302, 303, 307, 308) && redirects < 5) {
                val loc = c.getHeaderField("Location") ?: return c
                c.disconnect()
                currentUrl = URL(URL(currentUrl), loc).toString()
                redirects++
            } else {
                return c
            }
        }
    }

    private fun emitEvent(type: String, data: String) {
        mainHandler.post {
            eventSink?.success(mapOf("type" to type, "data" to data))
        }
    }

    private fun extractShare(intent: Intent?): String? {
        if (intent == null) return null
        return when (intent.action) {
            Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)
            Intent.ACTION_PROCESS_TEXT ->
                intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            else -> null
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractShare(intent)?.let { emitEvent("shared", it) }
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
