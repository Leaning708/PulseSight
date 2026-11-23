package com.pulsesight.pulse_sight

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Android 16+ 实况通知(Live Updates / Promoted Ongoing Notification)控制器。
 *
 * 与既有「状态栏」低优先级通知(heart_rate_status / 10086)刻意分离:独立渠道、
 * 独立通知 ID、独立开关,二者可同时开启且互不覆盖。分离渠道的原因是两者的
 * 生命周期与静音策略不同(实况通知只覆盖连接期间),而不是旧渠道"不够格"——
 * 官方只要求渠道重要性不得为 IMPORTANCE_MIN,IMPORTANCE_LOW 同样可以提升。
 *
 * 系统把通知提升为状态栏胶囊需要同时满足:声明 POST_PROMOTED_NOTIFICATIONS、
 * setOngoing(true)、setRequestPromotedOngoing(true)、有 contentTitle、
 * 不使用 RemoteViews / setColorized / groupSummary、渠道非 IMPORTANCE_MIN。
 */
class LiveUpdateNotificationController(
  private val activity: Activity,
  private val onDismissed: () -> Unit,
) {
  companion object {
    private const val TAG = "PulseSightLiveUpdate"

    /** Android 16(API 36)起存在 Live Updates 相关公开 API。 */
    private const val API_36 = 36

    /** 系统设置项:小米焦点通知协议版本,HyperOS 3 为 3。 */
    private const val FOCUS_PROTOCOL_KEY = "notification_focus_protocol"

    /** 小米焦点通知权限查询入口(provider 会校验调用方 uid)。 */
    private const val FOCUS_PROVIDER = "content://miui.statusbar.notification.public"

    /** 支持超级岛/焦点通知的最低协议版本。 */
    private const val MIN_FOCUS_PROTOCOL = 3

    private const val CHANNEL_ID = "heart_rate_live_update"
    private const val NOTIFICATION_ID = 10087
    private const val CONTENT_REQUEST_CODE = 10087
    private const val DELETE_REQUEST_CODE = 10088
    private const val ACTION_DISMISSED =
      "com.pulsesight.pulse_sight.ACTION_LIVE_UPDATE_DISMISSED"

    // 设置页 Action 用字面量而非 Settings 常量:这些常量在低版本 SDK 上不存在,
    // 一旦被 JVM 解析就会抛 NoSuchFieldError;字面量在任意版本都是安全字符串。
    private const val ACTION_MANAGE_PROMOTED =
      "android.settings.MANAGE_APP_PROMOTED_NOTIFICATIONS"
    private const val ACTION_APP_PROMOTION_SETTINGS =
      "android.settings.APP_NOTIFICATION_PROMOTION_SETTINGS"
    private const val ACTION_APP_NOTIFICATION_SETTINGS =
      "android.settings.APP_NOTIFICATION_SETTINGS"
    private const val EXTRA_APP_PACKAGE = "android.provider.extra.APP_PACKAGE"
  }

  private val notificationManager: NotificationManager
    get() = activity.getSystemService(NotificationManager::class.java)

  /** 当前心率快照:心形帧重发时复用,避免每秒重建整条通知。 */
  /** 息屏期间暂停重发,避免 AOD 每秒重跑入场动画(闪屏)。 */
  private val screenGate =
    ScreenStateGate(
      context = activity,
      onScreenOn = {
        if (currentStatus != "disconnected" || currentBpm != null) {
          post(log = false)
        }
      },
      onScreenOff = {
        // 息屏:撤掉通知,AOD / 锁屏上不显示(缓存保留,亮屏补发)。
        notificationManager.cancel(NOTIFICATION_ID)
      },
    )

  private var currentBpm: Int? = null
  private var currentStatus: String = "disconnected"
  private var currentDeviceName: String? = null
  private var currentSimulated = false

  private var receiverRegistered = false

  private val dismissReceiver =
    object : BroadcastReceiver() {
      override fun onReceive(context: Context?, intent: Intent?) {
        if (intent?.action == ACTION_DISMISSED) {
          // 用户手动划掉实况通知:交回 Dart 侧关闭开关,避免反复重弹。
          activity.runOnUiThread { onDismissed() }
        }
      }
    }

  /** 注册「用户划掉实况通知」的广播监听。 */
  fun register() {
    screenGate.start()
    if (receiverRegistered) return
    ContextCompat.registerReceiver(
      activity,
      dismissReceiver,
      IntentFilter(ACTION_DISMISSED),
      ContextCompat.RECEIVER_NOT_EXPORTED,
    )
    receiverRegistered = true
  }

  /** 释放广播监听。 */
  fun unregister() {
    screenGate.stop()
    if (!receiverRegistered) return
    runCatching { activity.unregisterReceiver(dismissReceiver) }
    receiverRegistered = false
  }

  /**
   * 当前系统是否支持实况通知。
   *
   * 36.1 及以上直接可用;36.0 上若系统已允许本应用提升(厂商回移植),
   * 同样视为可用。
   */
  fun isSupported(): Boolean {
    // 只判断「系统是否具备实况通知能力」,不看用户授权:授权由
    // [canPostPromotedNotifications] 在开启流程里检查,否则用户在系统里关掉
    // 实况通知后,整行开关会消失,连「去设置」的入口都没有了。
    return Build.VERSION.SDK_INT >= API_36
  }

  /**
   * 当前应用是否真的能发布被提升的通知。
   *
   * 需要两个层面的授权同时满足:
   * 1. Android 标准:`POST_PROMOTED_NOTIFICATIONS`(系统设置里的「实时动态」);
   * 2. 小米 HyperOS:`焦点通知` 开关。实测只开「实时动态」不开「焦点通知」时,
   *    通知只会显示成普通状态栏通知,不会出现胶囊/岛,因此必须一并校验。
   */
  fun canPostPromotedNotifications(): Boolean {
    if (Build.VERSION.SDK_INT < API_36) return false
    val manager = notificationManager
    if (!manager.areNotificationsEnabled()) return false
    if (!manager.canPostPromotedNotifications()) return false
    return miuiFocusAllowed()
  }

  /**
   * 小米 HyperOS 上是否存在「焦点通知」授权。
   *
   * 仅在焦点通知协议 >= 3(HyperOS 3)时校验;其它系统或旧版本没有这个开关,
   * 直接放行,避免误伤非小米机型。
   */
  private fun miuiFocusAllowed(): Boolean {
    val protocol =
      runCatching {
        Settings.System.getInt(
          activity.contentResolver,
          FOCUS_PROTOCOL_KEY,
          0,
        )
      }.getOrDefault(0)
    if (protocol < MIN_FOCUS_PROTOCOL) return true
    val allowed =
      runCatching {
        val extras = Bundle().apply { putString("package", activity.packageName) }
        val result =
          activity.contentResolver.call(
            Uri.parse(FOCUS_PROVIDER),
            "canShowFocus",
            null,
            extras,
          )
        result?.getBoolean("canShowFocus", false) ?: false
      }.getOrElse {
        Log.w(TAG, "query canShowFocus failed", it)
        false
      }
    if (!allowed) Log.d(TAG, "miui focus notification is off")
    return allowed
  }

  /**
   * 跳转系统「实况通知」设置页。
   *
   * 不同版本/厂商的设置页 Action 不一致,按优先级逐个尝试,最后回退到本应用的
   * 通知设置页;找不到接收方时静默跳过,不抛异常。
   */
  fun openPromotionSettings() {
    if (Build.VERSION.SDK_INT < API_36) {
      startSettings(ACTION_APP_NOTIFICATION_SETTINGS)
      return
    }
    val actions =
      listOf(
        ACTION_MANAGE_PROMOTED,
        ACTION_APP_PROMOTION_SETTINGS,
        ACTION_APP_NOTIFICATION_SETTINGS,
      )
    for (action in actions) {
      if (startSettings(action)) {
        Log.d(TAG, "opened notification settings via $action")
        return
      }
    }
    Log.w(TAG, "no activity accepts any known promoted-notification settings action")
  }

  private fun startSettings(action: String): Boolean {
    val intent =
      Intent(action).apply {
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        putExtra(EXTRA_APP_PACKAGE, activity.packageName)
      }
    if (intent.resolveActivity(activity.packageManager) == null) return false
    return runCatching { activity.startActivity(intent) }.isSuccess
  }

  /** 展示或刷新实时心率实况通知。 */
  fun show(
    bpm: Int?,
    status: String,
    deviceName: String?,
    isSimulated: Boolean,
  ) {
    if (Build.VERSION.SDK_INT < API_36) return
    val dataChanged =
      bpm != currentBpm ||
        status != currentStatus ||
        deviceName != currentDeviceName ||
        isSimulated != currentSimulated
    currentBpm = bpm
    currentStatus = status
    currentDeviceName = deviceName
    currentSimulated = isSimulated

    // 息屏(AOD/Doze)期间不重发:小米 AOD 每次更新都会重跑入场动画,导致闪烁。
    if (!screenGate.isOn) return

    ensureNotificationChannel()
    post(log = dataChanged)
  }

  /** 按当前缓存的心率快照发布通知。 */
  private fun post(log: Boolean) {
    val bpm = currentBpm
    val status = currentStatus
    val deviceName = currentDeviceName
    val isSimulated = currentSimulated

    // 胶囊只展示极短文本(官方建议 ≤ 7 字符),直接放 BPM 数字。
    val chipText =
      when {
        status == "connected" && bpm != null -> bpm.toString()
        status == "connecting" -> "..."
        else -> "--"
      }
    val title =
      when {
        status == "connected" && bpm != null -> "$bpm bpm"
        status == "connecting" -> "正在连接心率设备…"
        else -> "未连接心率设备"
      }
    val sourceText =
      when {
        isSimulated -> "模拟心率模式"
        !deviceName.isNullOrBlank() -> deviceName
        else -> "蓝牙心率监测"
      }
    val contentText =
      when (status) {
        "connected" -> "实时监测中 · $sourceText"
        "connecting" -> "正在建立连接 · $sourceText"
        else -> "已断开连接 · $sourceText"
      }

    val launchIntent =
      Intent(activity, MainActivity::class.java).apply {
        flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK
      }
    val contentPendingIntent =
      PendingIntent.getActivity(
        activity,
        CONTENT_REQUEST_CODE,
        launchIntent,
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
      )

    // 用户划掉时走 deleteIntent,回调 Dart 侧关闭开关。
    val deleteIntent =
      Intent(ACTION_DISMISSED).apply {
        setPackage(activity.packageName)
      }
    val deletePendingIntent =
      PendingIntent.getBroadcast(
        activity,
        DELETE_REQUEST_CODE,
        deleteIntent,
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
      )

    val builder =
      NotificationCompat.Builder(activity, CHANNEL_ID)
        .setSmallIcon(R.drawable.ic_heart_red)
        .setColor(0xFFFF5252.toInt())
        .setContentTitle(title)
        .setContentText(contentText)
        .setStyle(NotificationCompat.BigTextStyle().bigText(contentText))
        .setOngoing(true)
        .setRequestPromotedOngoing(true)
        .setShortCriticalText(chipText)
        .setOnlyAlertOnce(true)
        .setSilent(true)
        .setShowWhen(false)
        .setCategory(NotificationCompat.CATEGORY_STATUS)
        // 锁屏实况是产品目标之一,显式声明可见性。
        .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
        .setContentIntent(contentPendingIntent)
        .setDeleteIntent(deletePendingIntent)

    val notification = builder.build()

    if (log) logDiagnostics(notification)
    notificationManager.notify(NOTIFICATION_ID, notification)
  }

  /** 关闭实况通知(程序内取消不会触发 deleteIntent)。 */
  fun cancel() {
    // 清空缓存:否则亮屏回调会按旧快照把通知重新发出来(开关已关却复活)。
    currentBpm = null
    currentStatus = "disconnected"
    currentDeviceName = null
    currentSimulated = false
    notificationManager.cancel(NOTIFICATION_ID)
  }

  /**
   * 打印一次诊断信息。
   *
   * 「系统到底有没有提升」的唯一硬证据是已发布通知上的 FLAG_PROMOTED_ONGOING;
   * 而 notify 是异步 IPC,当次读不到,所以这里记录的是「上一次发布」的结果,
   * 首条日志为 false 属正常现象,第二条起才反映真实状态。
   */
  private fun logDiagnostics(notification: Notification) {
    val posted =
      notificationManager.activeNotifications
        .firstOrNull { it.id == NOTIFICATION_ID }
        ?.notification
    val promoted =
      posted != null && posted.flags and Notification.FLAG_PROMOTED_ONGOING != 0
    Log.d(
      TAG,
      "sdk=${Build.VERSION.SDK_INT} " +
        // SDK_INT_FULL 是 API 36 新增字段,低版本访问会 NoSuchFieldError,
        // 因此只在确认达到 36 后读取。
        (if (Build.VERSION.SDK_INT >= API_36) "fullSdk=${Build.VERSION.SDK_INT_FULL} " else "") +
        "notificationsEnabled=${notificationManager.areNotificationsEnabled()} " +
        "canPostPromoted=${notificationManager.canPostPromotedNotifications()} " +
        "promotable=${notification.hasPromotableCharacteristics()} " +
        "promoted=$promoted",
    )
  }

  private fun ensureNotificationChannel() {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
    val manager = notificationManager
    if (manager.getNotificationChannel(CHANNEL_ID) != null) return
    val channel =
      NotificationChannel(
        CHANNEL_ID,
        "实况心率",
        // 官方只禁止 IMPORTANCE_MIN;DEFAULT 保证能被提升且不打断用户,
        // 声音与震动单独关掉。
        NotificationManager.IMPORTANCE_DEFAULT,
      ).apply {
        description = "在状态栏胶囊与锁屏实况展示当前心率"
        setShowBadge(false)
        setSound(null, null)
        enableVibration(false)
      }
    manager.createNotificationChannel(channel)
  }
}
