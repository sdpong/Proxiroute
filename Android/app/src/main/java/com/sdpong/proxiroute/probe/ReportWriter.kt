package com.sdpong.proxiroute.probe

import android.content.Context
import android.os.Build
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * What the probe saw, written down.
 *
 * The file goes where a person can reach it without root: the folder the
 * system gives this app on the card. It can be pulled with
 *
 *   adb pull /sdcard/Android/data/com.sdpong.proxiroute/files/
 */
object ReportWriter {

    fun write(
        context: Context,
        networks: List<NetworkRow>,
        sims: List<SimRow>,
        flows: List<SeenFlow>
    ): File {
        val directory = context.getExternalFilesDir(null) ?: context.filesDir
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val file = File(directory, "probe-report-$stamp.txt")
        val known = flows.count { it.answer is OwnerAnswer.Known }
        val named = flows.count { flow ->
            val answer = flow.answer
            answer is OwnerAnswer.Known && answer.packages.none { it.startsWith("uid:") }
        }
        file.writeText(buildString {
            appendLine("ProxiRoute 能力探针报告")
            appendLine("时间：$stamp")
            appendLine("平台：${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})")
            appendLine("归属命中：$known / ${flows.size}")
            appendLine("拿到包名：$named / $known")
            appendLine()
            appendLine("=== 卡 ===")
            sims.forEach {
                appendLine(
                    "槽位 ${it.slotIndex} 订阅 ${it.subscriptionId} 运营商 ${it.carrierName ?: "?"} " +
                        "数据网络 ${it.dataNetwork?.let { network -> NetworkId.of(network) } ?: "取不到"} " +
                        "(${it.mappingSource})"
                )
            }
            appendLine()
            appendLine("=== 网络 ===")
            networks.forEach {
                appendLine(
                    "网络 ${it.id} 传输 ${it.transports.joinToString("/")} " +
                        "接口 ${it.interfaceName ?: "?"} 地址 ${it.addresses.joinToString(",")} " +
                        "卡 ${it.subscriptionId ?: "未识别"} (${it.mappingSource})"
                )
            }
            appendLine()
            appendLine("=== 连接 ===")
            flows.forEach { flow ->
                val owner = when (val answer = flow.answer) {
                    is OwnerAnswer.Known -> answer.packages.joinToString(",") + " (uid ${answer.uid})"
                    is OwnerAnswer.Unknown -> "不在隧道里"
                    is OwnerAnswer.Refused -> "机器拒绝"
                    is OwnerAnswer.Unsupported -> "问不了：${answer.reason}"
                }
                appendLine(
                    "${flow.sourceAddress}:${flow.sourcePort} -> " +
                        "${flow.destinationAddress}:${flow.destinationPort}  $owner"
                )
            }
        })
        return file
    }
}
