# WorkManager 2.9.1 的数据库 WorkDatabase 由 Room 生成实现类，运行时通过反射
# 按「<Database>_Impl」类名实例化（Class.forName(...).newInstance()）。
# room-runtime 自带的 consumer 规则只写了 `-keep class * extends androidx.room.RoomDatabase`
# （不带成员），R8 会把 WorkDatabase_Impl 的无参构造器当成无用代码删掉，导致
# 应用启动时在 androidx.startup.InitializationProvider 里崩：
#   Failed to create an instance of class androidx.work.impl.WorkDatabase
# 这里把 RoomDatabase 子类及其成员（含无参构造器）整体保留。
-keep class * extends androidx.room.RoomDatabase { *; }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }

# WorkManager 通过反射按类名创建 Worker，保留构造器与类名。
-keep class * extends androidx.work.ListenableWorker {
    public <init>(...);
}
-keep class androidx.work.WorkerParameters { *; }
# 本应用的后台补拉 Worker 明确保留，避免被裁剪 / 改名。
-keep class com.hobo.app.NotificationPollWorker { *; }
