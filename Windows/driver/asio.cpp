// x64 ASIO COM interface. The host supplies non-interleaved double buffers.
// The Windows USB Audio 2.0 pin pair uses two interleaved WaveRT packets.
#include "volt_ks.h"
#include <avrt.h>
#include <atomic>
#include <new>
#include <process.h>
using namespace volt;

namespace {
constexpr GUID id={0xb66bbe59,0x078e,0x4f67,{0x8e,0x6a,0x20,0x94,0xf6,0x98,0xda,0xc3}};
constexpr char name[]="AP Volt Float ASIO";
constexpr long ok=0, absent=-1000, invalid=-998, badArg=-997, failed=-996, noMemory=-994;
constexpr long float32LSB=19;
struct Channel {long index,input,active,group,type; char name[32];};
struct Buffers {long input,index; void* data[2];};
struct Clock {long index,channel,group,current; char name[32];};
struct Words {ULONG hi,lo;};
// ASIO 2 time info followed by an unused time-code area (no SMPTE clock).
#pragma pack(push,4)
struct StreamTime {
    long reserved[4];
    double speed;
    Words timestamp,position;
    double rate;
    ULONG valid;
    char extra[12],timeCode[84];
};
#pragma pack(pop)
static_assert(sizeof(StreamTime)==148);
struct Callbacks {
    void (*swap)(long,long);
    void (*rateChanged)(double);
    long (*message)(long,long,void*,double*);
    void* (*timed)(void*,long,long);
};
static_assert(sizeof(void*)==8 && sizeof(Buffers)==24 && sizeof(Channel)==52);
std::atomic<long> objects{0};
struct Driver final: IUnknown {
    std::atomic<ULONG> refs{1};
    Filter filter;
    Pin in,out;
    Handle cancel,thread;
    unsigned threadId=0;
    std::atomic<uint64_t> position{0},nanos{0};
    std::atomic<ULONG> missed{0};
    int rate=48000,frames=0;
    char error[124]="OK";
    Callbacks callbacks={};
    float *routes[10]={};
    std::vector<float> storage,render;
    bool ready=false,timed=false;
    Driver(){++objects;}
    ~Driver(){stop();--objects;}
    HRESULT WINAPI QueryInterface(REFIID iid,void** pp) override {
        if(!pp)return E_POINTER;
        *pp=nullptr;
        if(iid!=IID_IUnknown && iid!=id)return E_NOINTERFACE;
        *pp=this; AddRef();return S_OK;
    }
    ULONG WINAPI AddRef() override{return ++refs;}
    ULONG WINAPI Release() override{auto n=--refs;if(!n)delete this;return n;}
    void fail(Error err){snprintf(error,sizeof(error),"%s (Win32 %lu)",err.stage,err.code);}
    int minimum()const{return rate>96000?512:rate>48000?256:128;}
    int preferred()const{return rate>96000?2048:1024;}
    void pump(){
        LARGE_INTEGER frequency;
        QueryPerformanceFrequency(&frequency);
        ULONG nextIn=0,nextOut=1;
        uint64_t sample=0;
        int half=0,queued=0,head=0;
        bool started=false;
        HANDLE events[]={cancel.h,in.event.h,out.event.h};
        ULONGLONG lastInput=GetTickCount64(),lastOutput=lastInput;
        for(;;){
            // Both pins have their own clock notifications. Never hold up capture
            // waiting for playback. Keep completed blocks outside the host buffers.
            DWORD result=WaitForMultipleObjects(3,events,FALSE,1500);
            if(result==WAIT_OBJECT_0)return;
            auto now=GetTickCount64();
            if(result>WAIT_OBJECT_0+2 || now-lastInput>1500 || now-lastOutput>1500)
                throw Error{"KS notification timeout",ERROR_TIMEOUT};
            if(result==WAIT_OBJECT_0+1){
                Pin::Captured packet;
                try{packet=in.readPacket();}
                catch(Error e){
                    // A late notification can refer to an already consumed packet.
                    if(e.code==ERROR_NOT_READY)continue;
                    throw;
                }
                lastInput=now;
                if(packet.number!=nextIn){
                    sample+=uint64_t(ULONG(packet.number-nextIn))*frames;
                    ++missed;
                }
                nextIn=packet.number+1;
                const float* src=in.buffer.data+(packet.number&1)*frames*6;
                if(in.buffer.barrier)MemoryBarrier();
                for(int c=0;c<6;c++)if(routes[c]){
                    float* dst=routes[c]+half*frames;
                    for(int i=0;i<frames;i++)dst[i]=src[i*6+c];
                }
                for(int c=6;c<10;c++)if(routes[c])std::fill_n(routes[c]+half*frames,frames,0.f);
                position=sample;
                nanos=uint64_t(packet.qpc/frequency.QuadPart)*1000000000ULL+
                      (packet.qpc%frequency.QuadPart)*1000000000ULL/frequency.QuadPart;
                if(timed){
                    StreamTime time={};
                    time.speed=1.0;time.rate=rate;
                    getSamplePosition(&time.position,&time.timestamp);
                    time.valid=time.timestamp.hi||time.timestamp.lo?7:6;
                    callbacks.timed(&time,half,1);
                }else callbacks.swap(half,1);
                if(queued==4){++missed;head=(head+1)%4;--queued;}
                auto block=render.data()+((head+queued)%4)*frames*4;
                for(int c=0;c<4;c++){
                    const float* source=routes[6+c];
                    if(source)source+=half*frames;
                    for(int i=0;i<frames;i++)block[4*i+c]=source?source[i]:0.f;
                }
                ++queued;
                half^=1; sample+=frames;
                continue;
            }
            ULONG count=out.packet();
            if(count==nextOut-1)continue;
            lastOutput=now;
            if(count!=nextOut)++missed;
            nextOut=count+1;
            float* dst=out.buffer.data+((count+1)&1)*frames*4;
            if(!started && queued>=2)started=true;
            if(started && queued){
                memcpy(dst,render.data()+head*frames*4,frames*4*sizeof(float));
                head=(head+1)%4;
                --queued;
            }else{
                if(started)++missed;
                memset(dst,0,frames*4*sizeof(float));
            }
            if(out.buffer.barrier)MemoryBarrier();
            try{out.writePacket(count+1);}
            catch(Error){
                if(out.packet()==count)throw;
                ++missed;
            }
        }
    }
    static unsigned __stdcall run(void* arg){
        auto self=static_cast<Driver*>(arg);
        DWORD task=0;
        HANDLE mm=AvSetMmThreadCharacteristicsW(L"Pro Audio",&task);
        if(mm)AvSetMmThreadPriority(mm,AVRT_PRIORITY_HIGH);
        try{self->pump();}
        catch(Error e){
            self->fail(e);
            self->out.shutdown(); self->in.shutdown();
            if(self->callbacks.message)self->callbacks.message(3,0,nullptr,nullptr);
        }
        if(mm)AvRevertMmThreadCharacteristics(mm);
        return 0;
    }

    // IASIO vtable order follows IUnknown. Windows x64 uses 32-bit long.
    virtual long init(void*){
        if(ready)return 1;
        try{
            filter.open();
            if(!filter.accepts(rate))for(int hz:rates)if(filter.accepts(hz)){rate=hz;break;}
            cancel.h=CreateEventW(nullptr,TRUE,FALSE,nullptr);
            check(cancel.h,"stop event");
            ready=true;return 1;
        }catch(Error e){fail(e);}
        catch(...){fail({"KS initialization",ERROR_OUTOFMEMORY});}
        filter.close();return 0;
    }
    virtual void getDriverName(char *s){if(s)strcpy(s,name);}
    virtual long getDriverVersion(){return 1;}
    virtual void getErrorMessage(char *s){if(s)strcpy(s,error);}
    virtual long start(){
        if(!frames || thread.h)return invalid;
        try{
            ResetEvent(cancel.h);
            missed=0;position=0;nanos=0;
            in.open(filter,true,rate,frames);
            out.open(filter,false,rate,frames);
            for(auto state:{KSSTATE_ACQUIRE,KSSTATE_PAUSE}){in.state(state);out.state(state);}
            out.writePacket(0);
            in.state(KSSTATE_RUN);out.state(KSSTATE_RUN);
            out.writePacket(1);
            thread.h=(HANDLE)_beginthreadex(nullptr,0,run,this,0,&threadId);
            check(thread.h,"stream thread");
            return ok;
        }catch(Error e){fail(e);stop();return failed;}
    }
    virtual long stop(){
        if(thread.h){
            SetEvent(cancel.h);
            if(GetCurrentThreadId()==threadId)return invalid;
            WaitForSingleObject(thread.h,INFINITE);
            thread.close();
        }
        out.shutdown();in.shutdown();return ok;
    }
    virtual long getChannels(long* a,long* b){if(!a||!b)return badArg;*a=6;*b=4;return ok;}
    virtual long getLatencies(long* a,long* b){
        if(!a||!b)return badArg;
        // Software buffering only. The USB and converter delays are not measured here.
        *a=frames?frames:preferred();
        *b=2*(*a);
        return ok;
    }
    virtual long getBufferSize(long* lo,long* hi,long* pref,long* step){
        if(!lo||!hi||!pref||!step)return badArg;
        *lo=minimum();*hi=4096;*pref=preferred();*step=-1;return ok;
    }
    virtual long canSampleRate(double r){return filter.accepts(r)?ok:absent;}
    virtual long getSampleRate(double* r){if(!r)return badArg;*r=rate;return ok;}
    virtual long setSampleRate(double r){
        if(r==rate)return ok;
        if(frames)return invalid;
        if(!filter.accepts(r))return absent;
        rate=(int)r;return ok;
    }
    virtual long getClockSources(Clock* c,long* n){
        if(!c||!n||*n<1)return badArg;
        *c={0,-1,-1,1,"USB device"};*n=1;return ok;
    }
    virtual long setClockSource(long index){return index==0?ok:badArg;}
    virtual long getSamplePosition(Words* s,Words* t){
        if(!s||!t)return badArg;
        auto n=position.load(),q=nanos.load();
        *s={ULONG(n>>32),ULONG(n)};*t={ULONG(q>>32),ULONG(q)};return ok;
    }
    static int slot(long input,long channel){
        if(channel<0 || channel>=(input?6:4))return -1;
        return (input?0:6)+channel;
    }
    virtual long getChannelInfo(Channel* c){
        if(!c)return badArg;
        int i=slot(c->input,c->index);
        if(i<0)return badArg;
        c->active=routes[i]!=nullptr;c->group=c->index/2;c->type=float32LSB;
        snprintf(c->name,sizeof(c->name),"Volt %s %ld",c->input?"In":"Out",c->index+1);
        return ok;
    }
    virtual long createBuffers(Buffers* b,long count,long size,Callbacks* cb){
        if(!ready||frames)return invalid;
        if(!b||!cb||count<1||count>10||size<minimum()||size>4096||(size&(size-1)))return badArg;
        bool used[10]={};
        for(int i=0;i<count;i++){
            int j=slot(b[i].input,b[i].index);
            if(j<0||used[j])return badArg;
            used[j]=true;
        }
        constexpr long supportsTimeInfo=7;
        timed=cb->message && cb->timed && cb->message(supportsTimeInfo,0,nullptr,nullptr)==1;
        if(!timed && !cb->swap)return badArg;
        try{storage.assign(count*size*2,0.f);render.resize(4*size*4);}catch(...){return noMemory;}
        for(int i=0;i<count;i++){
            auto base=storage.data()+2*i*size;
            routes[slot(b[i].input,b[i].index)]=base;
            b[i].data[0]=base;b[i].data[1]=base+size;
        }
        frames=size;callbacks=*cb;return ok;
    }
    virtual long disposeBuffers(){
        if(stop()!=ok)return invalid;
        frames=0;callbacks={};storage.clear();
        for(auto &p:routes)p=nullptr;
        return ok;
    }
    virtual long controlPanel(){
        wchar_t s[300];
        swprintf(s,std::size(s),L"USB 2010:002C   ·   KS / WaveRT\nFloat32   ·   6 输入 / 4 输出\n\n请在宿主中选择采样率与缓冲区。\n44.1 / 48 kHz     128 – 4096 帧\n88.2 / 96 kHz     256 – 4096 帧\n176.4 / 192 kHz   512 – 4096 帧");
        MessageBoxW(nullptr,s,L"AP Volt Float ASIO",MB_OK|MB_ICONINFORMATION);
        return ok;
    }
    virtual long future(long selector,void*){
        constexpr long canTimeInfo=10,success=0x3f4847a0;
        return selector==canTimeInfo?success:absent;
    }
    virtual long outputReady(){return absent;}
};
struct Factory final: IClassFactory {
    std::atomic<ULONG> refs{1};
    Factory(){++objects;}
    ~Factory(){--objects;}
    HRESULT WINAPI QueryInterface(REFIID iid,void** pp) override {
        if(!pp)return E_POINTER;
        *pp=nullptr;
        if(iid!=IID_IUnknown && iid!=IID_IClassFactory)return E_NOINTERFACE;
        *pp=this;AddRef();return S_OK;
    }
    ULONG WINAPI AddRef() override{return ++refs;}
    ULONG WINAPI Release() override{auto n=--refs;if(!n)delete this;return n;}
    HRESULT WINAPI CreateInstance(IUnknown* outer,REFIID iid,void** pp) override {
        if(outer)return CLASS_E_NOAGGREGATION;
        auto d=new(std::nothrow) Driver;
        if(!d)return E_OUTOFMEMORY;
        auto hr=d->QueryInterface(iid,pp);d->Release();return hr;
    }
    HRESULT WINAPI LockServer(BOOL lock) override{objects+=lock?1:-1;return S_OK;}
};
}
extern "C" __declspec(dllexport) HRESULT WINAPI DllCanUnloadNow(){return objects==0?S_OK:S_FALSE;}
extern "C" __declspec(dllexport) HRESULT WINAPI DllGetClassObject(REFCLSID cls,REFIID iid,void** pp){
    if(cls!=id)return CLASS_E_CLASSNOTAVAILABLE;
    auto f=new(std::nothrow) Factory;
    if(!f)return E_OUTOFMEMORY;
    auto hr=f->QueryInterface(iid,pp);f->Release();return hr;
}

