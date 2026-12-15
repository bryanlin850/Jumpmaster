import Cocoa
class Test: NSObject, NSApplicationDelegate {
 let window=NSWindow(contentRect:NSRect(x:0,y:0,width:680,height:360), styleMask:[.titled,.closable],backing:.buffered,defer:false)
 let heading=NSTextField(labelWithString:"Jumpmaster Test")
 let btn=NSButton(title:"Verify connection",target:nil,action:nil)
 func applicationDidFinishLaunching(_ note: Notification) {
  window.title="Jumpmaster Test"
  // Entering the test request in Claude can otherwise cover the target.
  window.level = .floating
  window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
  window.hidesOnDeactivate = false
  window.center()
  heading.alignment = .center
  heading.font=NSFont.systemFont(ofSize:33,weight:.semibold)
  heading.frame=NSRect(x:20,y:224,width:640,height:52)
  window.contentView!.addSubview(heading)
  btn.frame=NSRect(x:185,y:120,width:310,height:64)
  btn.isBordered=true
  btn.controlSize = .large
  btn.font=NSFont.systemFont(ofSize:22,weight:.medium)
  btn.target=self
  btn.action = #selector(clicked)
  btn.bezelStyle = .push
  btn.hasDestructiveAction = false
  btn.bezelColor = .systemBlue
  window.contentView!.addSubview(btn)
  window.makeKeyAndOrderFront(nil)
  NSApp.activate(ignoringOtherApps:true)
  print("Window ready"); fflush(stdout)
  DispatchQueue.main.asyncAfter(deadline:.now()+160){ NSApp.terminate(nil) }
 }
 @objc func clicked() {
  let n=Int.random(in:2000...9000)
  heading.stringValue="Code: \(n)"
  btn.isEnabled=false
  print("Received button click, code: \(n)"); fflush(stdout)
  DispatchQueue.main.asyncAfter(deadline:.now()+20){ NSApp.terminate(nil) }
 }
}
let app=NSApplication.shared
let test=Test()
app.delegate=test
app.setActivationPolicy(.regular)
app.run()
