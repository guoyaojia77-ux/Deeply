# PdfBox-Android：按名字加载字体和编码表，别被裁掉
-keep class com.tom_roush.pdfbox.** { *; }
-keep class com.tom_roush.fontbox.** { *; }
-keep class com.tom_roush.harmony.** { *; }
# JPEG2000 解码是可选依赖，没装
-dontwarn com.gemalto.jp2.**
-dontwarn com.tom_roush.pdfbox.filter.JPXFilter

# 原生加固桥接（RegisterNatives 查找类名与静态方法签名）
-keep class app.pockettavern.pocket_tavern.ShieldBridge {
    static native byte[] u(android.content.Context, int, byte[]);
}
