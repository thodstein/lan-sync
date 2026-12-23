package com.lansync.lan_sync

import android.app.assist.AssistStructure
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import android.text.InputType
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.widget.RemoteViews

/** Запись для автозаполнения (хранится только в памяти процесса). */
data class LanAutofillEntry(
    val title: String,
    val username: String,
    val password: String,
    val url: String,
    val totp: String = "",
)

/**
 * Кэш расшифрованных записей Vault для AutofillService. Заполняется из Flutter
 * только при включённой функции и разблокированном приложении; очищается при
 * блокировке приложения или выключении автозаполнения.
 */
object LanAutofillStore {
    @Volatile
    private var entries: List<LanAutofillEntry> = emptyList()

    @Suppress("UNCHECKED_CAST")
    fun setEntries(raw: List<*>) {
        val parsed = mutableListOf<LanAutofillEntry>()
        for (item in raw) {
            val map = item as? Map<String, Any?> ?: continue
            val password = map["password"]?.toString().orEmpty()
            if (password.isEmpty()) {
                continue
            }
            parsed.add(
                LanAutofillEntry(
                    title = map["title"]?.toString().orEmpty(),
                    username = map["username"]?.toString().orEmpty(),
                    password = password,
                    url = map["url"]?.toString().orEmpty(),
                    totp = map["totp"]?.toString().orEmpty(),
                ),
            )
            if (parsed.size >= 100) {
                break
            }
        }
        entries = parsed
    }

    fun clear() {
        entries = emptyList()
    }

    fun snapshot(): List<LanAutofillEntry> = entries
}

/**
 * Android AutofillService LAN Sync: предлагает сохранённые логины/пароли из
 * Vault в полях входа других приложений и браузеров.
 */
class LanAutofillService : AutofillService() {
    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback,
    ) {
        val entries = LanAutofillStore.snapshot()
        val structure = request.fillContexts.lastOrNull()?.structure
        if (entries.isEmpty() || structure == null) {
            callback.onSuccess(null)
            return
        }
        val usernameIds = mutableListOf<AutofillId>()
        val passwordIds = mutableListOf<AutofillId>()
        val otpIds = mutableListOf<AutofillId>()
        for (i in 0 until structure.windowNodeCount) {
            collectNode(structure.getWindowNodeAt(i).rootViewNode, usernameIds, passwordIds, otpIds)
        }
        if (usernameIds.isEmpty() && passwordIds.isEmpty() && otpIds.isEmpty()) {
            callback.onSuccess(null)
            return
        }
        val otpOnly = usernameIds.isEmpty() && passwordIds.isEmpty()
        val response = FillResponse.Builder()
        val seen = mutableSetOf<String>()
        var count = 0
        for (entry in entries) {
            val hasOtp = entry.totp.isNotBlank() && otpIds.isNotEmpty()
            if (otpOnly && !hasOtp) {
                continue
            }
            val dedupeKey = "${entry.title}|${entry.username}|${entry.password}|${entry.totp}"
            if (!seen.add(dedupeKey)) {
                continue
            }
            val title = entry.title.ifBlank { "LAN Sync" }
            val label =
                when {
                    otpOnly && entry.username.isBlank() -> "$title · код"
                    entry.username.isBlank() -> title
                    else -> "$title · ${entry.username}"
                }
            val presentation =
                RemoteViews(packageName, android.R.layout.simple_list_item_1).apply {
                    setTextViewText(android.R.id.text1, label)
                }
            val dataset = Dataset.Builder(presentation)
            if (entry.username.isNotEmpty()) {
                for (id in usernameIds) {
                    dataset.setValue(id, AutofillValue.forText(entry.username))
                }
            }
            for (id in passwordIds) {
                dataset.setValue(id, AutofillValue.forText(entry.password))
            }
            if (hasOtp) {
                for (id in otpIds) {
                    dataset.setValue(id, AutofillValue.forText(entry.totp))
                }
            }
            response.addDataset(dataset.build())
            count++
            if (count >= 10) {
                break
            }
        }
        if (count == 0) {
            callback.onSuccess(null)
        } else {
            callback.onSuccess(response.build())
        }
    }

    override fun onSaveRequest(
        request: SaveRequest,
        callback: SaveCallback,
    ) {
        callback.onSuccess()
    }

    private fun collectNode(
        node: AssistStructure.ViewNode,
        usernames: MutableList<AutofillId>,
        passwords: MutableList<AutofillId>,
        otpIds: MutableList<AutofillId>,
    ) {
        val id = node.autofillId
        if (id != null) {
            val hints = node.autofillHints?.map { it.lowercase() }?.toSet() ?: emptySet()
            val inputType = node.inputType
            val variation = inputType and InputType.TYPE_MASK_VARIATION
            val inputClass = inputType and InputType.TYPE_MASK_CLASS
            val isPassword =
                hints.any { it.contains("password") } ||
                    variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
            val isOtp =
                hints.any {
                    it.contains("otp") ||
                        it.contains("onetimecode") ||
                        it.contains("one-time-code") ||
                        it.contains("verification") ||
                        it.contains("2fa") ||
                        it.contains("totp")
                }
            if (isPassword) {
                if (!passwords.contains(id)) {
                    passwords.add(id)
                }
            } else if (isOtp) {
                if (!otpIds.contains(id)) {
                    otpIds.add(id)
                }
            } else {
                val isUsernameField =
                    hints.any {
                        it.contains("username") || it.contains("email") || it.contains("phone")
                    } ||
                        (
                            inputClass == InputType.TYPE_CLASS_TEXT &&
                                node.className?.contains("EditText") == true
                        )
                if (isUsernameField && !usernames.contains(id)) {
                    usernames.add(id)
                }
            }
        }
        for (i in 0 until node.childCount) {
            collectNode(node.getChildAt(i), usernames, passwords, otpIds)
        }
    }
}
