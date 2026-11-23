package com.pulsesight.pulse_sight

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.PowerManager
import androidx.core.content.ContextCompat

/**
 * 屏幕状态闸门:息屏(AOD / Doze)期间暂停通知刷新。
 *
 * 亮屏时正常发布通知,息屏时把通知撤掉(默认行为),因此 AOD / 锁屏上
 * 完全不会出现心率卡片,也不会因为反复重发而触发动画。
 *
 * 小米 HyperOS 的 AOD 每收到一次焦点通知更新,就会重跑一遍「入场动画」
 * (`AODView: onUpdate ... needAnimate: true` + `AnimationHelper.doAnimationToNotification`)。
 * 心率每秒刷新一次时,息屏显示会因此反复闪动。这里在熄屏时只缓存最新快照、
 * 不再重发通知,亮屏后立刻补发一帧,既消除闪烁又保证亮屏内容是最新的。
 */
internal class ScreenStateGate(
  private val context: Context,
  private val onScreenOn: () -> Unit,
  private val onScreenOff: () -> Unit,
) {
  /** 当前是否处于亮屏(含 AOD 之外的正常交互状态)。 */
  var isOn: Boolean = false
    private set

  private var registered = false

  private val powerManager: PowerManager?
    get() = context.getSystemService(PowerManager::class.java)

  private val receiver =
    object : BroadcastReceiver() {
      override fun onReceive(context: Context?, intent: Intent?) {
        when (intent?.action) {
          Intent.ACTION_SCREEN_ON -> {
            isOn = true
            // 亮屏立即用缓存快照补一帧,避免显示停留在息屏前的旧值。
            onScreenOn()
          }
          Intent.ACTION_SCREEN_OFF -> {
            isOn = false
            // 息屏直接撤掉通知:连静态一帧都不出现在 AOD 上。
            onScreenOff()
          }
        }
      }
    }

  /** 读取当前屏幕状态并开始监听变化。 */
  fun start() {
    isOn = powerManager?.isInteractive ?: true
    if (registered) return
    val filter =
      IntentFilter().apply {
        addAction(Intent.ACTION_SCREEN_ON)
        addAction(Intent.ACTION_SCREEN_OFF)
      }
    ContextCompat.registerReceiver(
      context,
      receiver,
      filter,
      ContextCompat.RECEIVER_NOT_EXPORTED,
    )
    registered = true
  }

  /** 停止监听。 */
  fun stop() {
    if (!registered) return
    runCatching { context.unregisterReceiver(receiver) }
    registered = false
  }
}
