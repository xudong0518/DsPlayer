package okhttp3;

/**
 * 仅编译期桩：与插件 dex 内置 okhttp 的同名类签名对齐，编译 compat dex 用，
 * 不会打进 jar_compat.dex（运行时由市场 jar 插件的 ClassLoader 提供真实实现）。
 */
public class OkHttpClient {
    public OkHttpClient() {
    }

    public static class Builder {
        public OkHttpClient build() {
            return new OkHttpClient();
        }
    }
}
