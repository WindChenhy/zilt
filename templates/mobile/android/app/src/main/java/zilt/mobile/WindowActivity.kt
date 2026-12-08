package zilt.mobile

// v0.10.8：第二窗口宿主。继承 MainActivity，manifest 用 standard + documentLaunchMode=always，
// 保证 window.create 每次拿到独立 Activity/WebView 实例。
class WindowActivity : MainActivity()
