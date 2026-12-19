using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.WebSockets;
using System.Collections.Generic;
using System.Collections.Concurrent;
using System.Drawing;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Security.Cryptography;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using System.Runtime.InteropServices;
using System.Linq;

class Capture : IDisposable {
 [StructLayout(LayoutKind.Sequential,Pack=2)] struct Format {
 public ushort type,channels; public int rate,bytes; public ushort align,bits,extra;
 }
 [StructLayout(LayoutKind.Sequential)] struct Header {
 public IntPtr data; public int size,used; public IntPtr user; public int flags,loops; public IntPtr next,reserved;
 }
 [DllImport("winmm")] static extern int waveInOpen(out IntPtr h,int dev,ref Format f,IntPtr cb,IntPtr ctx,int flags);
 [DllImport("winmm")] static extern int waveInPrepareHeader(IntPtr h,IntPtr p,int n);
 [DllImport("winmm")] static extern int waveInUnprepareHeader(IntPtr h,IntPtr p,int n);
 [DllImport("winmm")] static extern int waveInAddBuffer(IntPtr h,IntPtr p,int n);
 [DllImport("winmm")] static extern int waveInStart(IntPtr h);
 [DllImport("winmm")] static extern int waveInReset(IntPtr h);
 [DllImport("winmm")] static extern int waveInClose(IntPtr h);
 IntPtr handle;
 List<IntPtr> ring=new List<IntPtr>();
 int head,n=Marshal.SizeOf(typeof(Header));
 static void Check(int e){if(e!=0)throw new Exception("Microphone error "+e+". Check Windows default input and microphone privacy.");}
 public Capture(){
 var f=new Format{type=1,channels=1,rate=16000,bytes=32000,align=2,bits=16};
 Check(waveInOpen(out handle,-1,ref f,IntPtr.Zero,IntPtr.Zero,0));
 try{
 for(int i=0;i<24;i++){
 var p=Marshal.AllocHGlobal(n+3200);
 Marshal.StructureToPtr(new Header{data=p+n,size=3200},p,false);
 ring.Add(p);Check(waveInPrepareHeader(handle,p,n));Check(waveInAddBuffer(handle,p,n));
 }
 Check(waveInStart(handle));
 }catch{Dispose();throw;}
 }
 public void Read(Action<byte[]> sink,bool end){
 if(end)Check(waveInReset(handle));
 for(int i=0;i<ring.Count;i++){
 var p=ring[head];var h=(Header)Marshal.PtrToStructure(p,typeof(Header));
 if((h.flags&1)==0)break;
 if(h.used>0){var b=new byte[h.used];Marshal.Copy(h.data,b,0,b.Length);sink(b);}
 head=(head+1)%ring.Count;
 if(!end)Check(waveInAddBuffer(handle,p,n));
 }
 }
 public void Dispose(){
 if(handle==IntPtr.Zero)return;
 waveInReset(handle);
 foreach(var p in ring){if(waveInUnprepareHeader(handle,p,n)==0)Marshal.FreeHGlobal(p);}
 waveInClose(handle);handle=IntPtr.Zero;
 }
}
class Segments {
 public const int LimitSeconds=600;
 int bytes,quiet;
 public int Pending {get;private set;}
 public bool Add(int size,bool silent=false){
 bytes+=size;
 quiet=silent?quiet+size:0;
 // Prefer a 200 ms pause after 18 seconds. Stay below Scribe's automatic commit.
 if(bytes<30*32000&&(bytes<18*32000||quiet<6400))return false;
 Pending++;bytes=quiet=0;return true;
 }
 public bool End(){
 if(bytes==0)return false;
 Pending++;bytes=0;return true;
 }
 public void Received(){if(Pending>0)Pending--;}
}
class Speech {
 public const string Endpoint="wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=scribe_v3_live&audio_format=pcm_16000&multilang_mode=true&commit_strategy=manual";
 public bool Cleanup=true;
 public string SessionUrl {get{return Endpoint+(Cleanup?"&no_verbatim=true":"");}}
 public BlockingCollection<byte[]> audio=new BlockingCollection<byte[]>();
 public CancellationTokenSource cancel=new CancellationTokenSource((Segments.LimitSeconds+45)*1000);
 public List<string> parts=new List<string>();
 public int loud;
 public static int Active(byte[] b){
 int count=0;
 for(int i=0;i+640<=b.Length;i+=640){
 double energy=0;for(int j=i;j<i+640;j+=2){double v=BitConverter.ToInt16(b,j);energy+=v*v;}
 if(energy>320*110*110)count++;
 }return count;
 }
 public void Feed(byte[] b){loud+=Active(b);audio.Add(b);}
 public static string Clean(string s){return System.Text.RegularExpressions.Regex.Replace(s,@"[\p{Cc}\p{Zl}\p{Zp}]+"," ").Trim();}
 public static string Packet(byte[] b,bool last){
 return new JavaScriptSerializer().Serialize(new {message_type="input_audio_chunk",audio_base_64=Convert.ToBase64String(b),sample_rate=16000,commit=last});
 }
 public static string Parse(string json){
 var obj=new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(json);
 string type=(string)obj["message_type"];
 if(type=="committed_transcript")return Clean((string)obj["text"]);
 if(type=="session_started"||type=="partial_transcript"||type=="committed_transcript_with_timestamps")return null;
 throw new Exception("Scribe returned "+type+". Check key, speech permission and credits.");
 }
 async Task<string> Receive(ClientWebSocket socket,CancellationToken ct){
 byte[] buffer=new byte[16384];
 while(true){
 using(var msg=new MemoryStream()){
 WebSocketReceiveResult r;
 do{r=await socket.ReceiveAsync(new ArraySegment<byte>(buffer),ct);
 if(r.MessageType==WebSocketMessageType.Close)throw new Exception("Scribe disconnected. Check your API key and credits.");
 msg.Write(buffer,0,r.Count);
 }while(!r.EndOfMessage);
 var t=Parse(Encoding.UTF8.GetString(msg.ToArray()));if(t!=null)return t;
 }
 }
 }
 public async Task<string> Run(string key){
 var ct=cancel.Token;
 using(var socket=new ClientWebSocket()){
 socket.Options.SetRequestHeader("xi-api-key",key);
 var uri=new Uri(SessionUrl);
 using(var limit=CancellationTokenSource.CreateLinkedTokenSource(ct)){
 limit.CancelAfter(12000);
 await socket.ConnectAsync(uri,limit.Token);
 }
 var reply=Receive(socket,ct);
 var segments=new Segments();
 while(true){
 byte[] b;
 if(reply.IsCompleted){parts.Add(await reply);segments.Received();reply=Receive(socket,ct);}
 if(!audio.TryTake(out b,80,ct)){if(audio.IsCompleted)break;continue;}
 await socket.SendAsync(new ArraySegment<byte>(Encoding.UTF8.GetBytes(Packet(b,segments.Add(b.Length,Active(b)==0)))),WebSocketMessageType.Text,true,ct);
 }
 cancel.CancelAfter(20000);
 if(segments.End())await socket.SendAsync(new ArraySegment<byte>(Encoding.UTF8.GetBytes(Packet(new byte[6400],true))),WebSocketMessageType.Text,true,ct);
 while(segments.Pending>0){
 parts.Add(await reply);segments.Received();
 if(segments.Pending>0)reply=Receive(socket,ct);
 }
 cancel.CancelAfter(20000);
 return string.Join(" ",parts).Trim();
 }
 }
 public static async Task<string> Translate(string input,int mode,string key,CancellationToken token){
 using(var client=new HttpClient()){
 client.Timeout=TimeSpan.FromSeconds(12);
 client.DefaultRequestHeaders.Add("Authorization","DeepL-Auth-Key "+key);
 var js=new JavaScriptSerializer();
 string body=js.Serialize(new {text=new[]{input},target_lang=mode==9?"EN-US":"FR"});
 using(var result=await client.PostAsync(key.EndsWith(":fx")?"https://api-free.deepl.com/v2/translate":"https://api.deepl.com/v2/translate",new StringContent(body,Encoding.UTF8,"application/json"),token)){
 if(!result.IsSuccessStatusCode)throw new Exception("DeepL error "+(int)result.StatusCode+". Check your DeepL API key or quota.");
 var parsed=js.DeserializeObject(await result.Content.ReadAsStringAsync()) as Dictionary<string,object>;
 return Clean((string)((Dictionary<string,object>)((object[])parsed["translations"])[0])["text"]);
 }
 }
 }
}

class Native {
 [DllImport("user32")] public static extern bool RegisterHotKey(IntPtr h,int id,uint mods,uint vk);
 [DllImport("user32")] public static extern bool UnregisterHotKey(IntPtr h,int id);
 [DllImport("user32")] public static extern IntPtr GetForegroundWindow();
 [DllImport("user32")] public static extern short GetAsyncKeyState(int key);
 [DllImport("user32")] public static extern uint GetClipboardSequenceNumber();
 [DllImport("user32")] static extern uint SendInput(uint count,Input[] events,int size);
 [DllImport("user32")] static extern bool GetGUIThreadInfo(uint id,ref Info i);
 [StructLayout(LayoutKind.Sequential)] struct Info {public int size,flags;public IntPtr active,focus,capture,menu,move,caret;public Rectangle rect;}
 public static IntPtr Focus(){var i=new Info{size=Marshal.SizeOf(typeof(Info))};return GetGUIThreadInfo(0,ref i)?i.focus:IntPtr.Zero;}
 // x64 INPUT includes the padding required by MOUSEINPUT.
 [StructLayout(LayoutKind.Explicit,Size=40)] public struct Input {
 [FieldOffset(0)] public int type;[FieldOffset(8)]public ushort vk;[FieldOffset(10)]public ushort scan;[FieldOffset(12)]public int flags;
 }
 public static Input Key(ushort vk,ushort scan,int flags){return new Input{type=1,vk=vk,scan=scan,flags=flags};}
 public static Input[] Unicode(string s){
 var events=new List<Input>();foreach(char c in s){events.Add(Key(0,c,4));events.Add(Key(0,c,6));}return events.ToArray();
 }
 public static void Send(Input[] a){if(SendInput((uint)a.Length,a,40)!=a.Length)throw new Exception("Windows blocked typing. Use Copy last from the tray.");}
 public static bool Modified(){return new[]{16,17,18,91,92}.Any(k=>GetAsyncKeyState(k)<0);}
}
// Observe modifier taps without blocking shortcuts or storing typed characters.
class ControlTap {
 long since=-1;
 public bool Update(bool right,bool up,bool other,long now){
 if(!right||other){since=-1;return false;}
 if(!up){if(since<0)since=now;return false;}
 bool tap=since>=0&&now-since<=450;
 since=-1;return tap;
 }
 [StructLayout(LayoutKind.Sequential)] struct Device {public ushort page,usage;public uint flags;public IntPtr window;}
 [DllImport("user32")] static extern bool RegisterRawInputDevices(Device[] devices,uint count,int size);
 [DllImport("user32")] static extern uint GetRawInputData(IntPtr h,uint cmd,IntPtr data,ref uint size,uint header);
 public bool Listen(IntPtr window){
 return RegisterRawInputDevices(new[]{new Device{page=1,usage=6,flags=256,window=window}},1,Marshal.SizeOf(typeof(Device)));
 }
 public bool Read(IntPtr h){
 uint size=40;var data=Marshal.AllocHGlobal(40);
 try{
 if(GetRawInputData(h,0x10000003,data,ref size,24)!=40||Marshal.ReadInt32(data)!=1)return false;
 int flags=Marshal.ReadInt16(data,26);
 bool right=Marshal.ReadInt16(data,24)==0x1d&&(flags&2)!=0;
 bool other=right&&new[]{1,2,4,16,18,91,92,162}.Any(k=>Native.GetAsyncKeyState(k)<0);
 return Update(right,(flags&1)!=0,other,DateTime.UtcNow.Ticks/10000);
 }finally{Marshal.FreeHGlobal(data);}
 }
}
class Relay : Form {
 ControlTap tap=new ControlTap();
 NotifyIcon tray=new NotifyIcon();
 TextBox api,deep;
 ComboBox method;
 CheckBox practice,sounds,cleanup;
 bool cleanSpeech=true;
 Label status,keys;
 Button save;
 string path=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"RelayDictation","settings.bin");
 string last="",secret="",translator="";
 int output,mode;
 bool test,tone=true,changed,aborted,closing;
 IntPtr target,focus;
 Speech job;
 Capture mic;
 readonly System.Diagnostics.Stopwatch elapsed=new System.Diagnostics.Stopwatch();
 bool shortcutsReady;
 System.Windows.Forms.Timer timer=new System.Windows.Forms.Timer{Interval=40};
 static Color ink=Color.FromArgb(24,39,60),accent=Color.FromArgb(0,105,99);
 Label Line(string s,int y,int size,int height,bool bold){
 var l=new Label{Text=s,Left=26,Top=y,Width=464,Height=height,ForeColor=ink,Font=new Font("Segoe UI",size,bold?FontStyle.Bold:FontStyle.Regular)};
 Controls.Add(l);return l;
 }
 TextBox Field(int y){
 var t=new TextBox{Left=28,Top=y,Width=450,UseSystemPasswordChar=true,Font=new Font("Segoe UI",11)};Controls.Add(t);return t;
 }
 Button ActionButton(string text,int x,int y,int w,Action fn){
 var b=new Button{Text=text,Left=x,Top=y,Width=w,Height=38,BackColor=accent,ForeColor=Color.White,FlatStyle=FlatStyle.Flat};
 b.FlatAppearance.BorderSize=0;b.Click+=delegate{fn();};Controls.Add(b);return b;
 }
 public static byte[] Protect(string data){return ProtectedData.Protect(Encoding.UTF8.GetBytes(data),null,DataProtectionScope.CurrentUser);}
 public static string Decode(byte[] buf){return Encoding.UTF8.GetString(ProtectedData.Unprotect(buf,null,DataProtectionScope.CurrentUser));}
 [DllImport("user32")] static extern bool DestroyIcon(IntPtr icon);
 static Icon Badge(Color color){
 using(var bmp=new Bitmap(32,32))
 using(var g=Graphics.FromImage(bmp))
 using(var brush=new SolidBrush(color))
 using(var pen=new Pen(Color.White,3)){
 g.SmoothingMode=System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
 g.FillEllipse(brush,0,0,32,32);
 for(int i=-2;i<=2;i++){int h=new[]{9,6,3}[Math.Abs(i)];g.DrawLine(pen,16+i*5,16-h,16+i*5,16+h);}
 var ptr=bmp.GetHicon();try{using(var icon=Icon.FromHandle(ptr))return (Icon)icon.Clone();}finally{DestroyIcon(ptr);}
 }
 }
 readonly Icon idle=Badge(Color.Teal),live=Badge(Color.Crimson),waiting=Badge(Color.DarkOrange);
 public Relay(){
 Icon=idle;
 Text="Relay | Bilingual dictation";Font=new Font("Segoe UI",10);BackColor=Color.White;
 AutoScaleDimensions=new SizeF(96,96);AutoScaleMode=AutoScaleMode.Dpi;
 ClientSize=new Size(510,598);FormBorderStyle=FormBorderStyle.FixedDialog;MaximizeBox=false;StartPosition=FormStartPosition.CenterScreen;
 Line("Relay",20,22,44,true).ForeColor=accent;
 Line("Tap once to record. Tap the same key to finish.",72,11,28,false);
 keys=Line("Right Ctrl   Dictate       F9   English       F10   French",107,11,44,true);
 Line("ElevenLabs API key",157,10,24,true);api=Field(182);
 Line("DeepL API key   /   optional for F9 and F10",226,10,24,true);deep=Field(251);
 Line("Insert text using",298,10,24,true);
 method=new ComboBox{Left=28,Top=324,Width=450,DropDownStyle=ComboBoxStyle.DropDownList};
 method.Items.AddRange(new string[]{"Unicode typing   /   leaves clipboard untouched","Ctrl + V   /   temporarily uses the clipboard","Copy only   /   paste manually"});method.SelectedIndex=0;Controls.Add(method);
 sounds=new CheckBox{Left=28,Top=367,Width=450,Checked=true,Text="Play start and stop tones"};
 practice=new CheckBox{Left=28,Top=397,Width=460,Text="Test shortcuts with sample text (no mic or network)"};
 cleanup=new CheckBox{Left=28,Top=427,Width=460,Checked=true,Text="Remove fillers, stumbles and false starts"};
 Controls.Add(sounds);Controls.Add(practice);Controls.Add(cleanup);
 status=Line("Uses your default mic. Audio goes to ElevenLabs. Translation sends text to DeepL. Stops after 10 minutes.",468,10,58,false);
 save=ActionButton("Save and hide",28,537,175,SaveSettings);
 ActionButton("Copy last",216,537,129,CopyLast);
 ActionButton("Quit",359,537,118,Quit);
 try{
 if(File.Exists(path)){
 var v=Decode(File.ReadAllBytes(path)).Split('\n');
 cleanup.Checked=cleanSpeech=v.Length<6||v[5]!="0";
 api.Text=secret=v[0];deep.Text=translator=v[1];method.SelectedIndex=output=int.Parse(v[2]);sounds.Checked=tone=v[3]=="1";practice.Checked=test=v.Length>4&&v[4]=="1";
 }
 }catch{status.Text="Could not read saved keys. Enter them again.";}
 var menu=new ContextMenuStrip();menu.Items.Add("Settings",null,delegate{OpenSettings();});menu.Items.Add("Copy last",null,delegate{CopyLast();});
 menu.Items.Add("Cancel recording",null,delegate{Abort();});menu.Items.Add("Quit",null,delegate{Quit();});
 tray.ContextMenuStrip=menu;tray.DoubleClick+=delegate{OpenSettings();};tray.Icon=idle;tray.Text="Relay | Ready";tray.Visible=true;
 Shown+=delegate{if(Environment.GetCommandLineArgs().Contains("--tray")&&secret!="")Hide();else api.Focus();};
 var failed=new List<string>();if(!tap.Listen(Handle))failed.Add("Right Ctrl");
 for(int k=9;k<=10;k++)if(!Native.RegisterHotKey(Handle,k,0x4000,(uint)(111+k)))failed.Add("F"+k);
 if(failed.Count>0){keys.Text="Shortcut busy: "+string.Join(", ",failed)+". Close conflicting app and restart Relay.";keys.ForeColor=Color.Firebrick;}
 shortcutsReady=failed.Count==0;
 timer.Tick+=delegate{TickJob();};
 FormClosing+=(s,e)=>{if(!closing&&e.CloseReason==CloseReason.UserClosing){e.Cancel=true;Hide();}};
 }
 void OpenSettings(){Show();WindowState=FormWindowState.Normal;Activate();}
 void SaveSettings(){
 if(job!=null)return;
 try{
 string a=api.Text.Trim(),d=deep.Text.Trim();
 if(!practice.Checked&&a==""){status.Text="Enter your ElevenLabs key or choose test mode.";return;}
 Directory.CreateDirectory(Path.GetDirectoryName(path));
 File.WriteAllBytes(path,Protect(a+"\n"+d+"\n"+method.SelectedIndex+"\n"+(sounds.Checked?"1":"0")+"\n"+(practice.Checked?"1":"0")+"\n"+(cleanup.Checked?"1":"0")));
 cleanSpeech=cleanup.Checked;
 secret=a;translator=d;output=method.SelectedIndex;tone=sounds.Checked;test=practice.Checked;
 SetStatus(test?"Test mode (sample text only)":"Ready");Hide();
 }catch(Exception ex){status.Text=ex.Message;}
 }
 void SetStatus(string s){status.Text=s;tray.Text="Relay | "+s.Substring(0,Math.Min(52,s.Length));}
 void Warn(string s){SetStatus(s);tray.ShowBalloonTip(3500,"Relay",s,ToolTipIcon.Warning);}
 void CopyLast(){try{if(last!="")Clipboard.SetText(last);else Warn("No text yet.");}catch{Warn("Clipboard busy. Try again.");}}
 void Quit(){closing=true;Abort();for(int k=9;k<=10;k++)Native.UnregisterHotKey(Handle,k);tray.Visible=false;tray.Dispose();Close();}
 void Sound(int hz){if(tone)Task.Run(()=>{try{Console.Beep(hz,85);}catch{}});}
 bool Matches(){return target!=IntPtr.Zero&&Native.GetForegroundWindow()==target&&Native.Focus()==focus;}
 void TickJob(){
 if(job==null)return;
 if(!Matches())changed=true;
 if(mic!=null)try{mic.Read(job.Feed,false);}catch(Exception ex){Abort();Warn(ex.Message);return;}
 if(recording&&elapsed.Elapsed.TotalSeconds>=Segments.LimitSeconds)Stop();
 }
 bool recording;
 TaskCompletionSource<string> fake;
 void Stop(){
 if(!recording)return;
 recording=false;Sound(520);tray.Icon=waiting;SetStatus("Processing");
 if(test){fake.TrySetResult(mode==8?"Bonjour, ready to play ?":mode==9?"Hello, ready to play?":"Bonjour, prêt à jouer ?");return;}
 try{mic.Read(job.Feed,true);}catch(Exception ex){aborted=true;job.cancel.Cancel();Warn(ex.Message);}
 finally{mic.Dispose();mic=null;job.audio.CompleteAdding();}
 }
 void Abort(){
 if(job==null)return;aborted=true;recording=false;
 if(mic!=null){mic.Dispose();mic=null;}
 job.cancel.Cancel();if(fake!=null)fake.TrySetCanceled();SetStatus("Cancelled");
 }
 protected override void WndProc(ref Message m){
 // The per-user updater checks readiness and requests a clean exit only while idle.
 if(m.Msg==0x8051){m.Result=new IntPtr(job!=null||Visible?2:shortcutsReady&&secret!=""?1:3);return;}
 if(m.Msg==0x8052){
 if(job==null&&!Visible&&!closing){closing=true;m.Result=new IntPtr(1);BeginInvoke(new Action(Quit));}
 return;
 }
 if(m.Msg==0xff&&tap!=null&&tap.Read(m.LParam))BeginInvoke(new Action(()=>Toggle(8)));
 if(m.Msg==0x312){
 Toggle(m.WParam.ToInt32());return;
 }
 base.WndProc(ref m);
 }
 void Toggle(int k){
 if(closing)return;
 if(job==null)BeginJob(k);else if(recording&&k==mode)Stop();
 }
 async void BeginJob(int k){
 if(Native.GetForegroundWindow()==Handle){Warn("Focus another window first.");return;}
 if(!test&&(secret==""||(k!=8&&translator==""))){OpenSettings();Warn(k!=8&&translator==""?"Translation requires a DeepL API key.":"Enter your ElevenLabs API key.");return;}
 target=Native.GetForegroundWindow();focus=Native.Focus();mode=k;changed=aborted=false;
 job=new Speech{Cleanup=cleanSpeech};save.Enabled=false;
 try{
 if(!test)mic=new Capture();else fake=new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
 elapsed.Restart();recording=true;timer.Start();Sound(920);tray.Icon=live;
 SetStatus("Recording | "+(k==8?"Right Ctrl":"F"+k)+" to finish");
 string text=test?await fake.Task:await Task.Run(()=>job.Run(secret));
 if(aborted)return;
 if(recording)throw new Exception("Recording ended early. Please try again.");
 if(!test&&(job.loud<6||string.IsNullOrWhiteSpace(text))){Warn("No clear speech. Nothing inserted.");return;}
 last=text;
 if(!test&&mode!=8){
 try{last=await Speech.Translate(text,mode,translator,job.cancel.Token);}
 catch{if(!aborted)Warn("Translation failed. Copy last holds the original. Check DeepL access.");return;}
 }
 if(aborted||string.IsNullOrWhiteSpace(last))return;
 for(int i=0;i<20&&Native.Modified();i++)await Task.Delay(50);
 if(aborted)return;
 if(changed||!Matches()||Native.Modified()){Warn("Focus changed or modifier held. Use Copy last.");return;}
 await Insert(last);
 if(!aborted)SetStatus(test?"Test mode":"Ready");
 }catch(Exception ex){
 if(!aborted){
 string partial=string.Join(" ",job.parts).Trim();
 if(recording&&partial.Length>0){last=partial;Warn("Connection interrupted. Copy last has the completed speech segments.");}
 else Warn(ex is OperationCanceledException?"Timed out. Check network and API access.":ex is WebSocketException?"Scribe connection failed. Check network, model access, key and credits.":ex.Message);
 }}
 finally{
 timer.Stop();if(mic!=null){mic.Dispose();mic=null;}
 recording=false;job.cancel.Cancel();job.cancel.Dispose();job.audio.Dispose();job=null;fake=null;save.Enabled=true;
 if(!closing)tray.Icon=idle;
 }
 }
 async Task Insert(string s){
 if(output==0){Native.Send(Native.Unicode(s));return;}
 if(output==2){Clipboard.SetText(s);return;}
 var old=Clipboard.GetDataObject();
 if(old!=null&&old.GetFormats(false).Any(x=>x!="UnicodeText"&&x!="Text"&&x!="Locale"&&x!="OEMText")){
 Native.Send(Native.Unicode(s));return;
 }
 string previous=Clipboard.ContainsText()?Clipboard.GetText():null;
 Clipboard.SetText(s);uint seq=Native.GetClipboardSequenceNumber();
 try{
 if(!Matches()||Native.Modified())throw new Exception("Focus changed. Use Copy last.");
 Native.Send(new[]{Native.Key(17,0,0),Native.Key(86,0,0),Native.Key(86,0,2),Native.Key(17,0,2)});
 await Task.Delay(400);
 }finally{if(seq==Native.GetClipboardSequenceNumber()){if(previous==null)Clipboard.Clear();else Clipboard.SetText(previous);}}
 }
 [STAThread] public static void Main(){
 ServicePointManager.SecurityProtocol=SecurityProtocolType.Tls12;
 bool first;using(var single=new Mutex(true,"Local\\RelayBilingualTray_1",out first)){
 if(!first){MessageBox.Show("Relay is running. Double-click its tray icon for settings.");return;}
 Application.EnableVisualStyles();Application.SetCompatibleTextRenderingDefault(false);Application.Run(new Relay());
 }
 }
}
