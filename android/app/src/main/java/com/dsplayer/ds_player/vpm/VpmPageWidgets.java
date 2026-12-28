/* PageWidgets 最小真实实现：文字/分类/图标/搜索/底板/媒体卡片用宿主
 * Material 主题的原生控件拼装，不复制影视＋的主题资源。详情推荐网格
 * （recommendations）第一期未接入，保持 SDK 默认返回 null。 */
package com.dsplayer.ds_player.vpm;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.ColorFilter;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.widget.EditText;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import androidx.core.graphics.PathParser;
import com.fongmi.vodplus.module.MediaCard;
import com.fongmi.vodplus.module.ModuleUi;
import com.fongmi.vodplus.module.PageWidgets;
import java.util.List;
import java.util.function.IntConsumer;

final class VpmPageWidgets implements PageWidgets {
    private final Context context;
    private final VpmPageHost host;

    VpmPageWidgets(Context context, VpmPageHost host) {
        this.context = context;
        this.host = host;
    }

    @Override
    public TextView text(String value, Text style) {
        return ModuleUi.label(context, value, style);
    }

    @Override
    public TextView chip(String value, Runnable click) {
        TextView chip = ModuleUi.label(context, value, Text.BODY);
        chip.setText(value);
        chip.setPadding(dp(12), dp(6), dp(12), dp(6));
        chip.setBackground(rounded(themeColor(com.google.android.material.R.attr.colorSurfaceVariant, 0xFFE7E0EC), dp(16)));
        if (click != null) chip.setOnClickListener(view -> click.run());
        return chip;
    }

    @Override
    public ImageView icon(Icon icon, String description, Runnable click) {
        ImageView view = new ImageView(context);
        view.setImageDrawable(vector(iconPath(icon), 24));
        view.setContentDescription(description);
        int padding = dp(8);
        view.setPadding(padding, padding, padding, padding);
        if (click != null) view.setOnClickListener(v -> click.run());
        return view;
    }

    /** Material 图标 24×24 路径（与 ModuleTab.iconPath 同坐标系）。 */
    private static String iconPath(Icon icon) {
        switch (icon) {
            case SEARCH:
                return "M15.5,14h-0.79l-0.28,-0.27C15.41,12.59 16,11.11 16,9.5 16,5.91 13.09,3 9.5,3S3,5.91 3,9.5 5.91,16 9.5,16c1.61,0 3.09,-0.59 4.23,-1.57l0.27,0.28v0.79l5,4.99L20.49,19l-4.99,-5zM9.5,14C7.01,14 5,11.99 5,9.5S7.01,5 9.5,5 14,7.01 14,9.5 11.99,14 9.5,14z";
            case SETTINGS:
                return "M19.14,12.94c0.04,-0.3 0.06,-0.61 0.06,-0.94 0,-0.32 -0.02,-0.64 -0.07,-0.94l2.03,-1.58c0.18,-0.14 0.23,-0.41 0.12,-0.61l-1.92,-3.32c-0.12,-0.22 -0.37,-0.29 -0.59,-0.22l-2.39,0.96c-0.5,-0.38 -1.03,-0.7 -1.62,-0.94L14.4,2.81c-0.04,-0.24 -0.24,-0.41 -0.48,-0.41h-3.84c-0.24,0 -0.43,0.17 -0.47,0.41l-0.36,2.54c-0.59,0.24 -1.13,0.57 -1.62,0.94l-2.39,-0.96c-0.22,-0.08 -0.47,0 -0.59,0.22L2.74,8.87C2.62,9.08 2.66,9.34 2.86,9.48l2.03,1.58C4.84,11.36 4.8,11.69 4.8,12s0.02,0.64 0.07,0.94l-2.03,1.58c-0.18,0.14 -0.23,0.41 -0.12,0.61l1.92,3.32c0.12,0.22 0.37,0.29 0.59,0.22l2.39,-0.96c0.5,0.38 1.03,0.7 1.62,0.94l0.36,2.54c0.05,0.24 0.24,0.41 0.48,0.41h3.84c0.24,0 0.44,-0.17 0.47,-0.41l0.36,-2.54c0.59,-0.24 1.13,-0.56 1.62,-0.94l2.39,0.96c0.22,0.08 0.47,0 0.59,-0.22l1.92,-3.32c0.12,-0.22 0.07,-0.47 -0.12,-0.61L19.14,12.94zM12,15.6c-1.98,0 -3.6,-1.62 -3.6,-3.6s1.62,-3.6 3.6,-3.6 3.6,1.62 3.6,3.6 -1.62,3.6 -3.6,3.6z";
            case REFRESH:
                return "M17.65,6.35C16.2,4.9 14.21,4 12,4c-4.42,0 -7.99,3.58 -7.99,8s3.57,8 7.99,8c3.73,0 6.84,-2.55 7.73,-6h-2.08c-0.82,2.33 -3.04,4 -5.65,4 -3.31,0 -6,-2.69 -6,-6s2.69,-6 6,-6c1.66,0 3.14,0.69 4.22,1.78L13,11h7V4l-2.35,2.35z";
            case BACK:
                return "M20,11H7.83l5.59,-5.59L12,4l-8,8 8,8 1.41,-1.41L7.83,13H20v-2z";
            case FORWARD:
            default:
                return "M12,4l-1.41,1.41L16.17,11H4v2h12.17l-5.58,5.59L12,20l8,-8z";
        }
    }

    @Override
    public EditText search(String hint) {
        EditText input = new EditText(context);
        input.setHint(hint);
        input.setSingleLine(true);
        input.setPadding(dp(16), dp(10), dp(16), dp(10));
        input.setBackground(rounded(themeColor(com.google.android.material.R.attr.colorSurfaceVariant, 0xFFE7E0EC), dp(24)));
        return input;
    }

    @Override
    public void surface(View view) {
        view.setBackground(
                rounded(themeColor(com.google.android.material.R.attr.colorSurfaceVariant, 0xFFE7E0EC), dp(12)));
    }

    @Override
    public Drawable vector(String path, int sizeDp) {
        Path parsed = PathParser.createPathFromPathData(path);
        int color = themeColor(com.google.android.material.R.attr.colorOnSurface, 0xFF1D1B20);
        int size = dp(sizeDp);
        return new Drawable() {
            private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);

            {
                paint.setColor(color);
                paint.setStyle(Paint.Style.FILL);
            }

            @Override
            public void draw(Canvas canvas) {
                Rect bounds = getBounds();
                canvas.save();
                canvas.translate(bounds.left, bounds.top);
                canvas.scale(bounds.width() / 24f, bounds.height() / 24f);
                if (parsed != null) canvas.drawPath(parsed, paint);
                canvas.restore();
            }

            @Override
            public int getIntrinsicWidth() {
                return size;
            }

            @Override
            public int getIntrinsicHeight() {
                return size;
            }

            @Override
            public void setAlpha(int alpha) {
                paint.setAlpha(alpha);
            }

            @Override
            public void setColorFilter(ColorFilter filter) {
                paint.setColorFilter(filter);
            }

            @Override
            public int getOpacity() {
                return PixelFormat.TRANSLUCENT;
            }
        };
    }

    @Override
    public View categories(List<String> labels, int current, IntConsumer selected) {
        LinearLayout row = new LinearLayout(context);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setPadding(dp(8), dp(6), dp(8), dp(6));
        for (int i = 0; i < labels.size(); i++) {
            final int index = i;
            TextView item = chip(labels.get(i), () -> {
                if (selected != null) selected.accept(index);
            });
            if (i == current) {
                item.setBackground(
                        rounded(themeColor(com.google.android.material.R.attr.colorPrimaryContainer, 0xFFEADDFF), dp(16)));
            }
            LinearLayout.LayoutParams params =
                    new LinearLayout.LayoutParams(
                            LinearLayout.LayoutParams.WRAP_CONTENT,
                            LinearLayout.LayoutParams.WRAP_CONTENT);
            params.setMargins(dp(4), 0, dp(4), 0);
            row.addView(item, params);
        }
        HorizontalScrollView scroll = new HorizontalScrollView(context);
        scroll.setHorizontalScrollBarEnabled(false);
        scroll.addView(row);
        return scroll;
    }

    @Override
    public void mediaSurface(View view) {
        view.setBackground(
                rounded(themeColor(com.google.android.material.R.attr.colorSurfaceVariant, 0xFFE7E0EC), dp(8)));
    }

    @Override
    public void floatingAction(TextView action) {
        action.setBackground(
                rounded(themeColor(com.google.android.material.R.attr.colorPrimaryContainer, 0xFFEADDFF), dp(16)));
        action.setTextColor(themeColor(com.google.android.material.R.attr.colorOnPrimaryContainer, 0xFF21005D));
        action.setPadding(dp(16), dp(10), dp(16), dp(10));
    }

    @Override
    public MediaCard mediaCard(int widthDp, int imageHeightDp) {
        LinearLayout root = new LinearLayout(context);
        root.setOrientation(LinearLayout.VERTICAL);
        ImageView poster = new ImageView(context);
        poster.setScaleType(ImageView.ScaleType.CENTER_CROP);
        root.addView(
                poster,
                new LinearLayout.LayoutParams(dp(widthDp), dp(imageHeightDp)));
        TextView title = ModuleUi.label(context, "", Text.BODY);
        title.setMaxLines(2);
        title.setGravity(Gravity.START);
        root.addView(title);
        ProgressBar progress =
                new ProgressBar(context, null, android.R.attr.progressBarStyleHorizontal);
        progress.setMax(100);
        root.addView(
                progress,
                new LinearLayout.LayoutParams(
                        LinearLayout.LayoutParams.MATCH_PARENT, dp(4)));
        return new MediaCard() {
            @Override
            public View view() {
                return root;
            }

            @Override
            public void bind(String text, String imageUrl, String badge, int progressPercent,
                    Runnable click) {
                title.setText(badge == null || badge.isEmpty() ? text : text + " · " + badge);
                progress.setProgress(Math.max(0, Math.min(100, progressPercent)));
                progress.setVisibility(progressPercent > 0 ? View.VISIBLE : View.GONE);
                poster.setImageDrawable(null);
                if (imageUrl != null && !imageUrl.isEmpty()) host.image(imageUrl, poster);
                root.setOnClickListener(click == null ? null : view -> click.run());
            }

            @Override
            public void recycle() {
                poster.setImageDrawable(null);
                title.setText("");
                root.setOnClickListener(null);
            }
        };
    }

    private GradientDrawable rounded(int color, int radius) {
        GradientDrawable drawable = new GradientDrawable();
        drawable.setColor(color);
        drawable.setCornerRadius(radius);
        return drawable;
    }

    private int themeColor(int attr, int fallback) {
        TypedValue value = new TypedValue();
        if (context.getTheme().resolveAttribute(attr, value, true)) {
            if (value.type >= TypedValue.TYPE_FIRST_COLOR_INT
                    && value.type <= TypedValue.TYPE_LAST_COLOR_INT) return value.data;
            if (value.resourceId != 0) {
                try {
                    return context.getResources().getColor(value.resourceId, context.getTheme());
                } catch (RuntimeException ignored) {
                    return fallback;
                }
            }
        }
        return fallback;
    }

    private int dp(int value) {
        return ModuleUi.dp(context, value);
    }
}
