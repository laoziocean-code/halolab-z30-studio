package com.halolab.z30.halolab_z30_studio

import androidx.exifinterface.media.ExifInterface
import java.io.ByteArrayOutputStream
import java.io.File

object ExifGpsHelper {
    private const val XMP_HDR = "http://ns.adobe.com/xap/1.0/\u0000"

    /**
     * Losslessly injects GPS EXIF into a JPEG (including Motion Photo `LVP_*.JPG`).
     * Never overwrites existing GPS tags. Rebuilds clean Google/OPPO double-quoted XMP
     * when a trailing MP4 clip is attached so Douyin / system gallery continue playing it.
     */
    fun injectGpsLossless(
        srcBytes: ByteArray,
        lat: Double,
        lng: Double,
        alt: Double?,
    ): ByteArray {
        if (srcBytes.size < 16 ||
            (srcBytes[0].toInt() and 0xFF) != 0xFF ||
            (srcBytes[1].toInt() and 0xFF) != 0xD8
        ) {
            return srcBytes
        }

        val split = locateMotionPhotoSplit(srcBytes)
        val jpegPart = if (split != null) {
            srcBytes.copyOfRange(0, split.eoiEnd)
        } else {
            srcBytes
        }

        val tmp = File.createTempFile("hl_gps_", ".jpg")
        val updatedJpeg = try {
            tmp.writeBytes(jpegPart)
            val exif = ExifInterface(tmp.absolutePath)
            if (exif.latLong != null) {
                // Existing GPS tags must never be overwritten.
                return srcBytes
            }
            exif.setLatLong(lat, lng)
            if (alt != null && alt.isFinite()) {
                exif.setAltitude(alt)
            }
            exif.saveAttributes()
            tmp.readBytes()
        } catch (_: Exception) {
            return srcBytes
        } finally {
            tmp.delete()
        }

        if (split == null) {
            return updatedJpeg
        }

        val mp4Part = srcBytes.copyOfRange(split.mp4Start, split.mp4End)
        return rewriteMotionPhotoWithFreshXmp(updatedJpeg, mp4Part, split.presentationTsUs)
    }

    private data class MotionSplit(
        val eoiEnd: Int,
        val mp4Start: Int,
        val mp4End: Int,
        val presentationTsUs: String,
    )

    private fun locateMotionPhotoSplit(data: ByteArray): MotionSplit? {
        val totalLen = data.size
        if (totalLen < 1024) return null
        val headLen = minOf(totalLen, 131072)
        val headText = String(data, 0, headLen, Charsets.ISO_8859_1)
        val itemLenMatch = Regex("""Item:Mime=["']video/mp4["'][^>]*Item:Length=["'](\d+)["']""").find(headText)
            ?: Regex("""Item:Length=["'](\d+)["'][^>]*Item:Mime=["']video/mp4["']""").find(headText)
            ?: Regex("""MicroVideoOffset=["'](\d+)["']""").find(headText)
        val mp4Offset = itemLenMatch?.groupValues?.get(1)?.toIntOrNull() ?: return null
        if (mp4Offset <= 32 || mp4Offset >= totalLen) return null

        val mp4Start = totalLen - mp4Offset
        val isSeftTail = totalLen >= 32 &&
            String(data, totalLen - 32, 4, Charsets.ISO_8859_1) == "SEFH" &&
            String(data, totalLen - 4, 4, Charsets.ISO_8859_1) == "SEFT"
        val mp4End = if (isSeftTail) totalLen - 32 else totalLen
        if (mp4Start < 32 || mp4End - mp4Start <= 32) return null
        if (String(data, mp4Start + 4, 4, Charsets.ISO_8859_1) != "ftyp") return null

        val hasSamsungPrefix = mp4Start >= 24 &&
            data[mp4Start - 24] == 0.toByte() &&
            data[mp4Start - 23] == 0.toByte() &&
            data[mp4Start - 22] == 0x30.toByte() &&
            data[mp4Start - 21] == 0x0A.toByte() &&
            String(data, mp4Start - 16, 16, Charsets.ISO_8859_1) == "MotionPhoto_Data"
        val eoiEnd = if (hasSamsungPrefix) mp4Start - 24 else mp4Start
        if (eoiEnd < 4 ||
            (data[eoiEnd - 2].toInt() and 0xFF) != 0xFF ||
            (data[eoiEnd - 1].toInt() and 0xFF) != 0xD9
        ) {
            return null
        }
        val tsUs = Regex("""PresentationTimestampUs=["'](\d+)["']""").find(headText)?.groupValues?.get(1) ?: "0"
        return MotionSplit(eoiEnd, mp4Start, mp4End, tsUs)
    }

    private fun rewriteMotionPhotoWithFreshXmp(
        jpegBytes: ByteArray,
        mp4Bytes: ByteArray,
        tsUs: String,
    ): ByteArray {
        val xmpHdrBytes = XMP_HDR.toByteArray(Charsets.ISO_8859_1)
        var pos = 2
        var exifSeg: ByteArray? = null
        val otherSegs = mutableListOf<ByteArray>()
        var sosPos = -1
        while (pos + 4 <= jpegBytes.size) {
            if ((jpegBytes[pos].toInt() and 0xFF) != 0xFF) return jpegBytes + mp4Bytes
            val mk = jpegBytes[pos + 1].toInt() and 0xFF
            if (mk == 0xDA) {
                sosPos = pos
                break
            }
            val segLen = (((jpegBytes[pos + 2].toInt() and 0xFF) shl 8) or (jpegBytes[pos + 3].toInt() and 0xFF)) + 2
            if (segLen < 4 || pos + segLen > jpegBytes.size) return jpegBytes + mp4Bytes
            val seg = jpegBytes.copyOfRange(pos, pos + segLen)
            if (mk == 0xE1 && segLen >= 10 && String(seg, 4, 6, Charsets.ISO_8859_1) == "Exif\u0000\u0000") {
                if (exifSeg == null) exifSeg = seg else otherSegs.add(seg)
            } else if (mk == 0xE1 && segLen >= 33 && String(seg, 4, XMP_HDR.length, Charsets.ISO_8859_1) == XMP_HDR) {
                // Replace old XMP with freshly computed lengths.
            } else {
                otherSegs.add(seg)
            }
            pos += segLen
        }
        if (sosPos < 0) return jpegBytes + mp4Bytes

        val mp4Len = mp4Bytes.size
        val xml = """<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" xmlns:GCamera="http://ns.google.com/photos/1.0/camera/" xmlns:OpCamera="http://ns.oplus.com/photos/1.0/camera/" xmlns:Container="http://ns.google.com/photos/1.0/container/" xmlns:Item="http://ns.google.com/photos/1.0/container/item/" GCamera:MotionPhoto="1" GCamera:MotionPhotoVersion="1" GCamera:MotionPhotoPresentationTimestampUs="$tsUs" OpCamera:MotionPhotoPrimaryPresentationTimestampUs="$tsUs" OpCamera:MotionPhotoOwner="oplus" OpCamera:OLivePhotoVersion="2" OpCamera:VideoLength="$mp4Len"><Container:Directory><rdf:Seq><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="Primary" Item:Mime="image/jpeg" Item:Length="0" Item:Padding="0"/></rdf:li><rdf:li rdf:parseType="Resource"><Container:Item Item:Semantic="MotionPhoto" Item:Mime="video/mp4" Item:Length="$mp4Len" Item:Padding="0"/></rdf:li></rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>"""
        val xmpPayload = xmpHdrBytes + xml.toByteArray(Charsets.UTF_8)
        val xmpSegLen = xmpPayload.size + 2
        if (xmpSegLen > 0xFFFF) return jpegBytes + mp4Bytes

        val out = ByteArrayOutputStream(jpegBytes.size + mp4Bytes.size + xmpSegLen + 16)
        out.write(byteArrayOf(0xFF.toByte(), 0xD8.toByte()))
        if (exifSeg != null) out.write(exifSeg)
        out.write(byteArrayOf(0xFF.toByte(), 0xE1.toByte(), ((xmpSegLen ushr 8) and 0xFF).toByte(), (xmpSegLen and 0xFF).toByte()))
        out.write(xmpPayload)
        for (seg in otherSegs) out.write(seg)
        out.write(jpegBytes, sosPos, jpegBytes.size - sosPos)
        out.write(mp4Bytes)
        return out.toByteArray()
    }
}
