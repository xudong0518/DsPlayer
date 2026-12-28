/* 桌面快捷方式 trampoline：启动器只能拉 exported 组件，故以此转发到
 * 模块页面。只接受已安装且已启用的模块 id，转发后立即 finish，
 * 不渲染任何 UI。 */
package com.dsplayer.ds_player.vpm;

import android.app.Activity;
import android.os.Bundle;
import android.widget.Toast;

public final class VpmShortcutActivity extends Activity {
    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        String id = getIntent().getStringExtra(VpmModulePageActivity.EXTRA_MODULE_ID);
        try {
            VpmHost host = VpmHost.init(this);
            VpmRegistry.Record record = id == null ? null : host.registry().get(id);
            if (record == null) {
                Toast.makeText(this, "模块未安装", Toast.LENGTH_SHORT).show();
            } else if (!record.enabled) {
                Toast.makeText(this, "模块已停用：" + record.name, Toast.LENGTH_SHORT).show();
            } else {
                host.openPage(id, "", "");
            }
        } catch (Exception e) {
            Toast.makeText(this, "打开模块失败：" + e.getMessage(), Toast.LENGTH_SHORT).show();
        }
        finish();
    }
}
