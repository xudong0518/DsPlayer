/* VPM 宿主统一异常：errorKind 直接透传 Dart 桥，UI 按 kind 分流提示。 */
package com.dsplayer.ds_player.vpm;

public final class VpmException extends Exception {
    public final String kind;

    public VpmException(String kind, String message) {
        super(message);
        this.kind = kind;
    }

    public VpmException(String kind, String message, Throwable cause) {
        super(message, cause);
        this.kind = kind;
    }
}
