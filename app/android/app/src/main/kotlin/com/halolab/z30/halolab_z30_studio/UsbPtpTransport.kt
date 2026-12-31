package com.halolab.z30.halolab_z30_studio

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Lightweight zero-dependency Android USB-C OTG PTP/MTP Bulk transport
 * (Still Image Class 0x06 / Subclass 0x01 / Protocol 0x01, Nikon VID 0x04B0).
 */
class UsbPtpTransport(private val context: Context) {
    private val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
    private val permAction = "${context.packageName}.USB_PERMISSION"

    private var connection: UsbDeviceConnection? = null
    private var usbInterface: UsbInterface? = null
    private var epIn: UsbEndpoint? = null
    private var epOut: UsbEndpoint? = null
    private var txId: Int = 1
    private var connectedDeviceName: String = ""
    private val readBuf = ByteArray(MAX_BULK_CHUNK)

    private val lock = Any()

    companion object {
        // Android usbfs reliably caps single bulkTransfer calls at 16 KiB on many kernels/controllers.
        private const val MAX_BULK_CHUNK = 16 * 1024
        private val EMPTY_ZLP = ByteArray(0)
    }

    fun isConnected(): Boolean = synchronized(lock) {
        connection != null && epIn != null && epOut != null
    }

    fun connectedLabel(): String = synchronized(lock) { connectedDeviceName }

    fun listCameras(): List<Map<String, Any>> {
        val out = mutableListOf<Map<String, Any>>()
        for (dev in usbManager.deviceList.values) {
            if (isPtpDevice(dev)) {
                out.add(
                    mapOf(
                        "deviceName" to dev.deviceName,
                        "vendorId" to dev.vendorId,
                        "productId" to dev.productId,
                        "label" to (dev.productName ?: "Nikon USB Camera"),
                        "hasPermission" to usbManager.hasPermission(dev),
                    )
                )
            }
        }
        return out
    }

    private fun isPtpDevice(dev: UsbDevice): Boolean {
        if (dev.vendorId == 0x04B0) return true // Nikon
        for (i in 0 until dev.interfaceCount) {
            val iface = dev.getInterface(i)
            if (iface.interfaceClass == UsbConstants.USB_CLASS_STILL_IMAGE) return true
        }
        return false
    }

    private fun findPtpInterface(dev: UsbDevice): Triple<UsbInterface, UsbEndpoint, UsbEndpoint>? {
        for (i in 0 until dev.interfaceCount) {
            val iface = dev.getInterface(i)
            if (iface.interfaceClass != UsbConstants.USB_CLASS_STILL_IMAGE && dev.vendorId != 0x04B0) {
                continue
            }
            var inEp: UsbEndpoint? = null
            var outEp: UsbEndpoint? = null
            for (e in 0 until iface.endpointCount) {
                val ep = iface.getEndpoint(e)
                if (ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK) {
                    if (ep.direction == UsbConstants.USB_DIR_IN) inEp = ep
                    else if (ep.direction == UsbConstants.USB_DIR_OUT) outEp = ep
                }
            }
            if (inEp != null && outEp != null) return Triple(iface, inEp, outEp)
        }
        return null
    }

    private fun requestPermissionBlocking(dev: UsbDevice): Boolean {
        if (usbManager.hasPermission(dev)) return true
        val latch = CountDownLatch(1)
        val granted = AtomicBoolean(false)
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context, intent: Intent) {
                if (intent.action == permAction) {
                    val ok = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
                    granted.set(ok || usbManager.hasPermission(dev))
                    latch.countDown()
                }
            }
        }
        val filter = IntentFilter(permAction)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(receiver, filter)
        }
        try {
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val permIntent = Intent(permAction).setPackage(context.packageName)
            val pi = PendingIntent.getBroadcast(context, 0, permIntent, flags)
            usbManager.requestPermission(dev, pi)
            latch.await(20, TimeUnit.SECONDS)
        } finally {
            try {
                context.unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
        }
        return granted.get()
    }

    fun connect(preferredDeviceName: String? = null): String {
        disconnect()
        val dev = usbManager.deviceList.values.firstOrNull {
            (preferredDeviceName == null || it.deviceName == preferredDeviceName) && isPtpDevice(it)
        } ?: throw IllegalStateException("未检测到 USB 相机，请确认已用支持数据的 Type-C 线连接并开机")

        if (!requestPermissionBlocking(dev)) {
            throw SecurityException("未获得 USB 相机访问权限，请在系统弹窗中点击允许")
        }
        val triple = findPtpInterface(dev)
            ?: throw IllegalStateException("未找到 PTP 图像传输接口（Bulk IN/OUT）")
        val conn = usbManager.openDevice(dev)
            ?: throw IllegalStateException("无法打开 USB 设备，请拔插数据线重试")
        if (!conn.claimInterface(triple.first, true)) {
            conn.close()
            throw IllegalStateException("USB 接口被其他应用占用（如系统相册），请先关闭后重试")
        }
        synchronized(lock) {
            connection = conn
            usbInterface = triple.first
            epIn = triple.second
            epOut = triple.third
            txId = 1
            connectedDeviceName = dev.productName ?: "Nikon Z30 (USB)"
            // Drain any stale bytes left from a previous interrupted session.
            drainStaleInput(conn, triple.second)
        }
        return connectedDeviceName
    }

    private fun drainStaleInput(conn: UsbDeviceConnection, ep: UsbEndpoint) {
        for (i in 0 until 8) {
            val n = conn.bulkTransfer(ep, readBuf, readBuf.size, 30)
            if (n <= 0) break
        }
    }

    fun disconnect() {
        synchronized(lock) {
            try {
                usbInterface?.let { connection?.releaseInterface(it) }
            } catch (_: Exception) {
            }
            try {
                connection?.close()
            } catch (_: Exception) {
            }
            connection = null
            usbInterface = null
            epIn = null
            epOut = null
            connectedDeviceName = ""
        }
    }

    private fun bulkWriteAll(
        conn: UsbDeviceConnection,
        ep: UsbEndpoint,
        data: ByteArray,
        timeoutMs: Int,
        stage: String,
        opcodeHex: String,
    ) {
        var off = 0
        val maxPkt = if (ep.maxPacketSize > 0) ep.maxPacketSize else 512
        while (off < data.size) {
            val n = minOf(MAX_BULK_CHUNK, data.size - off)
            val sent = conn.bulkTransfer(ep, data, off, n, timeoutMs)
            if (sent <= 0) {
                throw IllegalStateException("USB 写入失败 [$stage op=$opcodeHex] (sent=$sent @ $off/${data.size})")
            }
            off += sent
        }
        // PTP-USB requires a Zero-Length Packet when a container ends exactly on maxPacketSize boundary.
        if (data.isNotEmpty() && data.size % maxPkt == 0) {
            conn.bulkTransfer(ep, EMPTY_ZLP, 0, minOf(timeoutMs, 500))
        }
    }

    private fun bulkReadPacket(
        conn: UsbDeviceConnection,
        ep: UsbEndpoint,
        timeoutMs: Int,
        opcodeHex: String,
    ): ByteArray {
        var got = 0
        for (attempt in 0 until 8) {
            got = conn.bulkTransfer(ep, readBuf, readBuf.size, timeoutMs)
            if (got != 0) break // skip occasional ZLP (0 bytes)
        }
        if (got < 12) {
            throw IllegalStateException("USB 读取容器头失败 [RX_HDR op=$opcodeHex] (got=$got)")
        }
        val bb = ByteBuffer.wrap(readBuf, 0, got).order(ByteOrder.LITTLE_ENDIAN)
        val totalLen = bb.getInt(0).toLong() and 0xFFFFFFFFL
        if (totalLen < 12L || totalLen > 128L * 1024L * 1024L) {
            throw IllegalStateException("USB 容器长度异常 [op=$opcodeHex]: $totalLen (got=$got)")
        }
        if (totalLen <= got.toLong()) {
            return readBuf.copyOfRange(0, totalLen.toInt())
        }
        val out = ByteArrayOutputStream(totalLen.toInt())
        out.write(readBuf, 0, got)
        var remaining = totalLen.toInt() - got
        var zeroStreak = 0
        while (remaining > 0) {
            val chunkLen = minOf(readBuf.size, remaining)
            val n = conn.bulkTransfer(ep, readBuf, chunkLen, timeoutMs)
            if (n == 0 && zeroStreak < 4) {
                zeroStreak++
                continue
            }
            if (n <= 0) {
                throw IllegalStateException("USB 续传中断 [RX_BODY op=$opcodeHex] (rem=$remaining/${totalLen}, n=$n)")
            }
            zeroStreak = 0
            out.write(readBuf, 0, n)
            remaining -= n
        }
        return out.toByteArray()
    }

    /**
     * Streams a Live Photo (`LVP_nnnn.JPG`) straight from camera SD card via `0x9F87`
     * directly to a local file in a single native loop (eliminating hundreds of Flutter
     * MethodChannel round-trips and UI thread hops).
     */
    fun downloadLiveToFile(
        folderNum: Int,
        fileNum: Int,
        totalSize: Int,
        outFile: java.io.File,
        chunkSize: Int = 256 * 1024,
        timeoutMs: Int = 15000,
    ): Long {
        outFile.parentFile?.mkdirs()
        var offset = 0
        var written = 0L
        java.io.BufferedOutputStream(java.io.FileOutputStream(outFile), 64 * 1024).use { bos ->
            while (offset < totalSize) {
                val req = minOf(chunkSize, totalSize - offset)
                val resp = executeCommand(
                    opcode = 0x9F87,
                    params = intArrayOf(folderNum, fileNum, offset, req),
                    sendData = null,
                    timeoutMs = timeoutMs,
                )
                val code = resp["code"] as Int
                if (code != 0x2001) {
                    throw IllegalStateException("WlExtReadLive 失败 (code=0x${code.toString(16).uppercase()} @ $offset)")
                }
                val chunk = resp["data"] as ByteArray
                if (chunk.isEmpty()) break
                bos.write(chunk)
                offset += chunk.size
                written += chunk.size
            }
            bos.flush()
        }
        return written
    }

    fun executeCommand(
        opcode: Int,
        params: IntArray,
        sendData: ByteArray?,
        timeoutMs: Int,
    ): Map<String, Any> {
        synchronized(lock) {
            val conn = connection ?: throw IllegalStateException("USB 相机未连接")
            val inEp = epIn ?: throw IllegalStateException("USB IN 端点缺失")
            val outEp = epOut ?: throw IllegalStateException("USB OUT 端点缺失")
            val tx = txId++
            val opHex = "0x" + (opcode and 0xFFFF).toString(16).uppercase()

            // 1. Command container (type = 1)
            val cmdLen = 12 + params.size * 4
            val cmdBuf = ByteBuffer.allocate(cmdLen).order(ByteOrder.LITTLE_ENDIAN)
            cmdBuf.putInt(cmdLen)
            cmdBuf.putShort(1.toShort())
            cmdBuf.putShort((opcode and 0xFFFF).toShort())
            cmdBuf.putInt(tx)
            for (p in params) cmdBuf.putInt(p)
            bulkWriteAll(conn, outEp, cmdBuf.array(), timeoutMs, "CMD_TX", opHex)

            // 2. Optional Data-Out container (type = 2)
            if (sendData != null) {
                val dataLen = 12 + sendData.size
                val dataBuf = ByteArray(dataLen)
                val hdr = ByteBuffer.wrap(dataBuf, 0, 12).order(ByteOrder.LITTLE_ENDIAN)
                hdr.putInt(dataLen)
                hdr.putShort(2.toShort())
                hdr.putShort((opcode and 0xFFFF).toShort())
                hdr.putInt(tx)
                System.arraycopy(sendData, 0, dataBuf, 12, sendData.size)
                bulkWriteAll(conn, outEp, dataBuf, timeoutMs, "DATA_TX", opHex)
            }

            // 3. Read Data-In (type = 2) and/or Response (type = 3), ignoring stale mismatched tx packets.
            var rxData = ByteArray(0)
            var skipped = 0
            while (true) {
                val pkt = bulkReadPacket(conn, inEp, timeoutMs, opHex)
                val bb = ByteBuffer.wrap(pkt).order(ByteOrder.LITTLE_ENDIAN)
                val type = bb.getShort(4).toInt() and 0xFFFF
                val code = bb.getShort(6).toInt() and 0xFFFF
                val pktTx = bb.getInt(8)
                if (pktTx != tx && skipped < 8) {
                    skipped++
                    continue
                }
                if (type == 2) {
                    rxData = if (pkt.size > 12) pkt.copyOfRange(12, pkt.size) else ByteArray(0)
                } else if (type == 3) {
                    val outParams = mutableListOf<Int>()
                    var off = 12
                    while (off + 4 <= pkt.size) {
                        outParams.add(bb.getInt(off))
                        off += 4
                    }
                    return mapOf(
                        "code" to code,
                        "params" to outParams,
                        "data" to rxData,
                    )
                }
            }
        }
    }
}
