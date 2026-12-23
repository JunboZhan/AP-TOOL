// Independent x64 ASIO host, no AP Tool or registration-free COM manifest.
// Default: resolve the installed driver as a DAW would. Pass a DLL for preflight.
#include <windows.h>
#include <cstdio>
#include <atomic>
#include <cmath>
#include <cstring>
struct Channel {long index,input,active,group,type; char name[32];};
struct Buffers {long input,index; void* data[2];};
struct Callbacks {
    void (*swap)(long,long);
    void (*rateChanged)(double);
    long (*message)(long,long,void*,double*);
    void* (*timed)(void*,long,long);
};
struct Asio : IUnknown {
    virtual long init(void*)=0;
    virtual void driverName(char*)=0;
    virtual long version()=0;
    virtual void error(char*)=0;
    virtual long start()=0;
    virtual long stop()=0;
    virtual long channels(long*,long*)=0;
    virtual long latency(long*,long*)=0;
    virtual long size(long*,long*,long*,long*)=0;
    virtual long supports(double)=0;
    virtual long getRate(double*)=0;
    virtual long setRate(double)=0;
    virtual long clocks(void*,long*)=0;
    virtual long clock(long)=0;
    virtual long position(void*,void*)=0;
    virtual long info(Channel*)=0;
    virtual long create(Buffers*,long,long,Callbacks*)=0;
    virtual long dispose()=0;
};
static std::atomic<int> blocks,errors;
static Buffers b[10];
static long count,n;
void process(long half,long){
    if(half<0||half>1){++errors;return;}
    for(int j=0;j<count;j++){
        auto p=static_cast<float*>(b[j].data[half]);
        if(!p){++errors;continue;}
        if(b[j].input){for(int i=0;i<n;i++)if(!std::isfinite(p[i]))++errors;}
        else memset(p,0,n*sizeof(float));
    }
    ++blocks;
}
static bool useTime;
long message(long m,long,void*,double*){if(m==3)++errors;return m==7 && useTime;}
void* timed(void* t,long i,long direct){
    double rate=0; ULONG flags=0;
    memcpy(&rate,(char*)t+40,8);memcpy(&flags,(char*)t+48,4);
    if(!useTime || (flags&6)!=6 || rate!=48000)++errors;
    process(i,direct);return nullptr;
}
int test(Asio* driver,bool stream){
    char name[124]={};
    if(!driver->init(nullptr))return 2;
    driver->driverName(name);
    long ins,outs,min,max,step;
    if(driver->channels(&ins,&outs)||ins!=6||outs!=4||driver->setRate(48000)||
       driver->size(&min,&max,&n,&step))return 3;
    printf("%s: %ld in, %ld out, 48000 Hz, %ld frames\n",name,ins,outs,n);
    for(int i=0;i<10;i++){
        Channel c={};c.input=i<6;c.index=i<6?i:i-6;
        if(driver->info(&c)||c.type!=19)return 4;
    }
    puts("All channels Float32LSB");
    if(!stream)return 0;
    for(int mode=0;mode<3;mode++){
        count=mode==0?10:2;useTime=mode!=0;blocks=0;errors=0;
        for(int i=0;i<count;i++) {
            b[i].input=mode==2||(mode==0 && i<6);
            b[i].index=mode==2?i+4:(i<6?i:i-6);
        }
        Callbacks cb={useTime?nullptr:process,nullptr,message,timed};
        if(driver->create(b,count,n,&cb))return 5;
        if(driver->start()){driver->dispose();return 6;}
        Sleep(900);
        driver->stop();
        driver->dispose();
        printf("mode %d: %d callbacks / %d errors\n",mode,blocks.load(),errors.load());
        if(blocks<30||errors)return 7;
    }
    return 0;
}
int wmain(int argc,wchar_t** argv){
    if(FAILED(CoInitializeEx(nullptr,COINIT_MULTITHREADED)))return 8;
    const wchar_t* expected=L"{B66BBE59-078E-4F67-8E6A-2094F698DAC3}";
    CLSID id;CLSIDFromString(expected,&id);
    Asio* driver=nullptr;
    HMODULE mod=nullptr;
    HRESULT hr=E_FAIL;
    if(argc==2){
        mod=LoadLibraryExW(argv[1],nullptr,LOAD_LIBRARY_SEARCH_SYSTEM32|LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR);
        if(!mod)return 9;
        auto factory=GetProcAddress(mod,"DllGetClassObject");
        if(!factory)return 10;
        IClassFactory* cf=nullptr;
        hr=reinterpret_cast<decltype(&DllGetClassObject)>(factory)(id,IID_IClassFactory,(void**)&cf);
        if(SUCCEEDED(hr)){hr=cf->CreateInstance(nullptr,id,(void**)&driver);cf->Release();}
    }else{
        wchar_t s[64];DWORD bytes=sizeof(s);
        if(RegGetValueW(HKEY_LOCAL_MACHINE,L"SOFTWARE\\ASIO\\AP Volt Float ASIO",L"CLSID",RRF_RT_REG_SZ,nullptr,s,&bytes)||
           _wcsicmp(s,expected)){puts("ASIO registration missing");return 11;}
        hr=CoCreateInstance(id,nullptr,CLSCTX_INPROC_SERVER,id,(void**)&driver);
    }
    if(FAILED(hr)){printf("COM activation failed: %08lx\n",hr);return 12;}
    int result=test(driver,argc!=3);
    if(result){char e[124]={};driver->error(e);printf("Failed %d: %s\n",result,e);}
    driver->Release();
    if(mod)FreeLibrary(mod);
    CoUninitialize();
    return result;
}
