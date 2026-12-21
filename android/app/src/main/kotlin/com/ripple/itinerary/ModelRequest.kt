package com.ripple.itinerary

import android.content.Context

/**
 * 统一的模型配置入口。
 *
 * 调试开关打开时，即使没有保存密钥也允许流程继续：
 * 原生层会先写请求日志，再以 debug_blocked 阻断发送。
 */
internal object ModelRequest {
    const val defaultUrl = "https://api.deepseek.com"
    const val defaultModel = "deepseek-flash"
    const val blockedCode = "debug_blocked"
    const val blockedMessage = "调试模式：已生成请求日志，未发送模型请求。"

    fun configuration(context: Context): ModelSettings.Configuration? {
        val saved = runCatching { ModelSettings.current(context) }.getOrNull()
        if (saved != null) return saved
        if (!DebugSettings.blockApi(context)) return null
        return ModelSettings.Configuration(defaultUrl, defaultModel, "")
    }
}
