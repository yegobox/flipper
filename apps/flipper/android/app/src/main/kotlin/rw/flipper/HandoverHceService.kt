package rw.flipper

import android.nfc.cardemulation.HostApduService
import android.os.Bundle
import android.os.SystemClock

/**
 * Lets the driver's phone hand over a branch transfer by tap: while the
 * Hand over screen is open, this phone answers like a contactless card with
 * the same `flipper-handover:v1:…` payload its QR shows. The receiving phone
 * selects [HandoverHce.AID] and verifies the payload exactly like a scan.
 *
 * It answers nothing unless the screen set a payload ([HandoverHce.show]) and
 * that payload's time has not run out.
 */
class HandoverHceService : HostApduService() {

    override fun processCommandApdu(commandApdu: ByteArray?, extras: Bundle?): ByteArray =
        HandoverHce.respond(commandApdu ?: ByteArray(0), SystemClock.elapsedRealtime())

    override fun onDeactivated(reason: Int) {
        // Nothing to reset: every read selects again.
    }
}

/** What the Hand over screen shows, shared with [HandoverHceService]. */
object HandoverHce {
    /** F0 (proprietary) + "FLIPPER" + version 01. Same as handover_nfc.dart. */
    const val AID = "F0464C495050455201"

    private val SW_OK = byteArrayOf(0x90.toByte(), 0x00)
    private val SW_NOT_READY = byteArrayOf(0x69, 0x85.toByte())
    private val SW_NOT_FOUND = byteArrayOf(0x6A, 0x82.toByte())
    private val SW_INS_UNSUPPORTED = byteArrayOf(0x6D, 0x00)
    private val AID_BYTES = hex(AID)

    @Volatile
    private var payload: ByteArray? = null

    /** [SystemClock.elapsedRealtime] after which [payload] is stale. */
    @Volatile
    private var validUntilElapsed: Long = 0

    fun show(text: String, validForMs: Long) {
        payload = text.toByteArray(Charsets.UTF_8)
        validUntilElapsed = SystemClock.elapsedRealtime() + validForMs.coerceAtLeast(0)
    }

    fun clear() {
        payload = null
        validUntilElapsed = 0
    }

    fun respond(apdu: ByteArray, nowElapsed: Long): ByteArray {
        if (apdu.size < 4) return SW_INS_UNSUPPORTED
        val cla = apdu[0].toInt() and 0xFF
        val ins = apdu[1].toInt() and 0xFF
        val p1 = apdu[2].toInt() and 0xFF
        return when {
            // SELECT by AID
            cla == 0x00 && ins == 0xA4 && p1 == 0x04 ->
                if (selects(apdu)) current(nowElapsed) else SW_NOT_FOUND
            // GET DATA
            cla == 0x80 && ins == 0xCA -> current(nowElapsed)
            else -> SW_INS_UNSUPPORTED
        }
    }

    private fun selects(apdu: ByteArray): Boolean {
        if (apdu.size < 5) return false
        val lc = apdu[4].toInt() and 0xFF
        if (lc != AID_BYTES.size || apdu.size < 5 + lc) return false
        return apdu.copyOfRange(5, 5 + lc).contentEquals(AID_BYTES)
    }

    private fun current(nowElapsed: Long): ByteArray {
        val bytes = payload ?: return SW_NOT_READY
        if (nowElapsed > validUntilElapsed) return SW_NOT_READY
        return bytes + SW_OK
    }

    private fun hex(s: String): ByteArray =
        ByteArray(s.length / 2) { i -> s.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
}
