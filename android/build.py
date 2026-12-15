from pathlib import Path
import subprocess,zipfile,os,shutil,base64
root=Path(__file__).resolve().parent
sdk=Path(os.environ.get('ANDROID_HOME',r'C:\Android\Sdk')); tools=sdk/'build-tools/35.0.0'; android=sdk/'platforms/android-35/android.jar'
exe,bat=('.exe','.bat') if os.name=='nt' else ('','')
build=root/'build';shutil.rmtree(build,ignore_errors=True);build.mkdir();(build/'classes').mkdir(exist_ok=True);(build/'dex').mkdir(exist_ok=True)
def run(args):
 print('>',str(args[0]),flush=True);subprocess.run([str(x) for x in args],check=True,shell=str(args[0]).endswith('.bat'))
with zipfile.ZipFile(root/'libs/tun2socks.aar') as z:z.extractall(build/'aar')
with zipfile.ZipFile(root/'libs/tun2socks-sources.jar') as z:z.extractall(build/'engine-src')
run([tools/('aapt2'+exe),'link','-o',build/'base.apk','--manifest',root/'AndroidManifest.xml','-I',android,'-A',root/'assets'])
run(['javac','-encoding','UTF-8','-source','8','-target','8','-cp',str(android),'-d',build/'classes',*root.glob('src/**/*.java'),*(build/'engine-src').rglob('*.java')])
run(['jar','cf',build/'app.jar','-C',build/'classes','.'])
run([tools/('d8'+bat),'--min-api','26','--lib',android,'--output',build/'dex',build/'app.jar'])
with zipfile.ZipFile(build/'base.apk','a',compression=zipfile.ZIP_DEFLATED) as z:
 z.write(build/'dex/classes.dex','classes.dex')
 for f in (build/'aar/jni').rglob('*.so'):z.write(f,'lib/'+f.relative_to(build/'aar/jni').as_posix())
run([tools/('zipalign'+exe),'-f','-p','4',build/'base.apk',build/'aligned.apk'])
ks=root/'signing.jks'
if os.environ.get('ANDROID_KEYSTORE_B64') and not ks.exists():ks=build/'signing.jks';ks.write_bytes(base64.b64decode(os.environ['ANDROID_KEYSTORE_B64']))
if not ks.exists():print('WARNING: no signing.jks, using a one-time key; the APK will not install over earlier versions',flush=True);run(['keytool','-genkeypair','-keystore',ks,'-storepass','simple-tunnel-local','-keypass','simple-tunnel-local','-alias','local','-keyalg','RSA','-keysize','2048','-validity','10000','-dname','CN=Simple Tunnel Local Build'])
run([tools/('apksigner'+bat),'sign','--ks',ks,'--ks-pass','pass:simple-tunnel-local','--out',build/'SimpleTunnel.apk',build/'aligned.apk'])
run([tools/('apksigner'+bat),'verify','--verbose',build/'SimpleTunnel.apk'])
print('APK:',build/'SimpleTunnel.apk')
