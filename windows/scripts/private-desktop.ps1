# Run the driver and its descendants on a separate, non-input desktop.
param([Parameter(Mandatory)][scriptblock]$Run)
$ErrorActionPreference='Stop'
$root=Split-Path (Split-Path $PSScriptRoot)
if(!('TestDesktop' -as [type])){
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class TestDesktop {
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct Startup {
        public int cb;
        public string reserved, desktop, title;
        public int x,y,w,h,cols,rows,fill,flags;
        public short show,size;
        public IntPtr data,input,output,error;
    }
    [StructLayout(LayoutKind.Sequential)] struct Info {public IntPtr process,thread;public int id,tid;}
    [DllImport("user32", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr CreateDesktop(string name, IntPtr device,IntPtr mode,int flags,uint access,IntPtr security);
    [DllImport("user32")] public static extern bool CloseDesktop(IntPtr d);
    [DllImport("kernel32",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool CreateProcess(string path,StringBuilder cmd,IntPtr ps, IntPtr ts,bool inherit,int flags,IntPtr env,string dir,ref Startup s,out Info info);
    [DllImport("kernel32")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32",SetLastError=true)] static extern uint WaitForSingleObject(IntPtr h,uint timeout);
    [DllImport("kernel32",SetLastError=true)] static extern bool GetExitCodeProcess(IntPtr h,out uint code);
    public static uint Run(string desktop,string path,string dir,string code){
        Startup s=new Startup();s.cb=Marshal.SizeOf(s);s.desktop=desktop;
        Info i;
        if(!CreateProcess(path,new StringBuilder("\""+path+"\""+" -NoProfile -NonInteractive -EncodedCommand "+code),IntPtr.Zero,IntPtr.Zero,false,0x08000000,IntPtr.Zero,dir,ref s,out i))throw new System.ComponentModel.Win32Exception();
        CloseHandle(i.thread);
        try {
            if(WaitForSingleObject(i.process,uint.MaxValue)!=0 || !GetExitCodeProcess(i.process,out uint status))
                throw new System.ComponentModel.Win32Exception();
            return status;
        } finally { CloseHandle(i.process); }
    }
}
"@
}
New-Item -Force -ItemType Directory "$root/artifacts/checks" |Out-Null
$id=[guid]::NewGuid().ToString('N')
$log="artifacts/checks/desktop-$id.log"
$code=@"
`$ErrorActionPreference='Stop'
`$PSNativeCommandUseErrorActionPreference=`$true
`$env:TEXEED_PRIVATE_DESKTOP='1'
try {
    & {
        $Run
    } *> '$log'
}catch{
    `$_ | Out-String | Add-Content '$log'
    `$_.ScriptStackTrace |Add-Content '$log'
    exit 1
}
"@
$command=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($code))
$name="TeXeedTest$id"
$desk=[TestDesktop]::CreateDesktop($name,0,0,0,0x10000000,0)
if(!$desk){throw 'Cannot create test desktop'}
try{
    $status=[TestDesktop]::Run($name,"$PSHOME/pwsh.exe",$root,$command)
    Get-Content "$root/$log"
    if($status -ne 0){throw "Desktop test failed ($status). See $log"}
}finally{
    [void][TestDesktop]::CloseDesktop($desk)
}
