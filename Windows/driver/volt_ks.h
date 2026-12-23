#pragma once
#define NOMINMAX
#include <windows.h>
#include <mmreg.h>
#include <ks.h>
#include <ksmedia.h>
#include <cfgmgr32.h>
#include <cstdio>
#include <vector>
#include <algorithm>
#include <cstring>
#include <cstdint>

namespace volt {
struct Error { const char *stage; DWORD code; };
struct Handle {
    HANDLE h=nullptr;
    Handle()=default;
    Handle(const Handle&)=delete;
    Handle& operator=(const Handle&)=delete;
    ~Handle(){ close(); }
    void close(){ if(h && h!=INVALID_HANDLE_VALUE) CloseHandle(h); h=nullptr; }
};
inline void check(bool ok,const char* where) {
    if(!ok) throw Error{where,GetLastError()};
}
inline DWORD property(HANDLE h,void* in,DWORD insize,void* out,DWORD outsize,const char* stage,HANDLE reusable=nullptr){
    OVERLAPPED ov={};
    Handle event;
    if(!reusable) reusable=event.h=CreateEventW(nullptr,TRUE,FALSE,nullptr);
    check(reusable,"event");
    ov.hEvent=reusable;
    DWORD n=0;
    if(!DeviceIoControl(h,IOCTL_KS_PROPERTY,in,insize,out,outsize,&n,&ov)){
        check(GetLastError()==ERROR_IO_PENDING,stage);
        if(WaitForSingleObject(ov.hEvent,2000)!=WAIT_OBJECT_0) CancelIoEx(h,&ov);
        check(GetOverlappedResult(h,&ov,&n,TRUE),stage);
    }
    return n;
}
inline KSPROPERTY key(GUID g,ULONG id,ULONG flags=KSPROPERTY_TYPE_GET){
    KSPROPERTY k={}; k.Set=g; k.Id=id; k.Flags=flags; return k;
}
constexpr int rates[]={44100,48000,88200,96000,176400,192000};
struct Filter: Handle {
    ULONG inPin=0,outPin=0;
    unsigned supported=0;
    DWORD query(ULONG pin,ULONG id,void* data,DWORD bytes) {
        KSP_PIN k={}; k.Property=key(KSPROPSETID_Pin,id); k.PinId=pin;
        return property(h,&k,sizeof(k),data,bytes,"KS pin info");
    }
    void open(){
        GUID cls=KSCATEGORY_AUDIO;
        ULONG length=0;
        if(CM_Get_Device_Interface_List_SizeW(&length,&cls,nullptr,0)!=CR_SUCCESS) throw Error{"KS enumeration",ERROR_NOT_FOUND};
        std::vector<wchar_t> paths(length+1);
        if(CM_Get_Device_Interface_ListW(&cls,nullptr,paths.data(),length,0)!=CR_SUCCESS) throw Error{"KS enumeration",ERROR_RETRY};
        const wchar_t* match=nullptr;
        for(auto p=paths.data();*p;p+=wcslen(p)+1){
            constexpr wchar_t prefix[]=LR"(\\?\USB#VID_2010&PID_002C&MI_00#)";
            if(_wcsnicmp(p,prefix,std::size(prefix)-1) || _wcsicmp(wcsrchr(p,L'\\'),L"\\msft_wave")) continue;
            if(match) throw Error{"Multiple 2010:002C devices",ERROR_DUP_NAME};
            match=p;
        }
        if(!match) throw Error{"2010:002C USB Audio 2.0 not found",ERROR_NOT_FOUND};
        h=CreateFileW(match,GENERIC_READ|GENERIC_WRITE,FILE_SHARE_READ|FILE_SHARE_WRITE,nullptr,OPEN_EXISTING,FILE_FLAG_OVERLAPPED,nullptr);
        check(h!=INVALID_HANDLE_VALUE,"KS filter");
        ULONG pins=0;
        query(0,KSPROPERTY_PIN_CTYPES,&pins,sizeof(pins));
        unsigned in=0,out=0;
        for(ULONG i=0;i<pins;++i) {
            ULONG comm=0,flow=0;
            query(i,KSPROPERTY_PIN_COMMUNICATION,&comm,sizeof(comm));
            if(comm!=KSPIN_COMMUNICATION_SINK) continue;
            query(i,KSPROPERTY_PIN_DATAFLOW,&flow,sizeof(flow));
            bool capture=flow==KSPIN_DATAFLOW_OUT;
            alignas(8) unsigned char buf[16384]={};
            auto size=query(i,KSPROPERTY_PIN_DATARANGES,buf,sizeof(buf));
            auto count=reinterpret_cast<KSMULTIPLE_ITEM*>(buf)->Count;
            unsigned mask=0;
            for(size_t j=0,off=8;j<count && off+sizeof(KSDATARANGE)<=size;j++){
                auto a=reinterpret_cast<KSDATARANGE_AUDIO*>(buf+off);
                auto &r=a->DataRange;
                if(r.FormatSize<sizeof(KSDATARANGE) || off+r.FormatSize>size) break;
                if(r.FormatSize>=sizeof(KSDATARANGE_AUDIO) && r.MajorFormat==KSDATAFORMAT_TYPE_AUDIO &&
                   r.SubFormat==KSDATAFORMAT_SUBTYPE_IEEE_FLOAT && r.Specifier==KSDATAFORMAT_SPECIFIER_WAVEFORMATEX &&
                   a->MaximumChannels==(capture?6u:4u) && a->MinimumBitsPerSample<=32 && a->MaximumBitsPerSample>=32){
                    for(unsigned k=0;k<std::size(rates);k++)
                        if((ULONG)rates[k]>=a->MinimumSampleFrequency && (ULONG)rates[k]<=a->MaximumSampleFrequency) mask|=1u<<k;
                }
                off+=(r.FormatSize+7)&~7u;
            }
            if(mask){ (capture?in:out)=mask; (capture?inPin:outPin)=i; }
        }
        supported=in&out;
        if(!supported) throw Error{"Float32 6in/4out unavailable",ERROR_NOT_SUPPORTED};
    }
    bool accepts(double rate)const {
        for(unsigned i=0;i<std::size(rates);++i) if(rates[i]==rate) return supported&(1u<<i);
        return false;
    }
};

// WaveRT properties missing from older MinGW ksmedia.h.
struct BufferRequest { KSPROPERTY key; void *base; ULONG bytes,count; };
struct Buffer { float* data; ULONG bytes; BOOL barrier; };
struct Pin: Handle {
    Handle event,io;
    bool registered=false;
    struct Captured { ULONG number,flags; ULONG64 qpc; BOOL more; };
    Captured readPacket(){
        auto k=key(KSPROPSETID_RtAudio,11);
        Captured c={};
        property(h,&k,sizeof(k),&c,sizeof(c),"capture packet",io.h);
        return c;
    }
    void writePacket(ULONG number){
        auto k=key(KSPROPSETID_RtAudio,12,KSPROPERTY_TYPE_SET);
        ULONG data[]={number,0,0};
        property(h,&k,sizeof(k),data,sizeof(data),"render packet",io.h);
    }
    void notify(bool enable){
        struct { KSPROPERTY k; HANDLE ev; } r={key(KSPROPSETID_RtAudio,enable?6:7,KSPROPERTY_TYPE_SET),event.h};
        property(h,&r,sizeof(r),nullptr,0,"notification");
        registered=enable;
    }
    ULONG packet(){
        auto k=key(KSPROPSETID_RtAudio,9);
        ULONG result=0;
        property(h,&k,sizeof(k),&result,sizeof(result),"packet count",io.h);
        return result;
    }
    Buffer buffer={};
    int channels=0;
    KSSTATE status=KSSTATE_STOP;
    void open(Filter& f,bool input,int rate,int frames) {
        channels=input?6:4;
        struct { KSPIN_CONNECT pin; KSDATAFORMAT data; WAVEFORMATEXTENSIBLE wave; } req={};
        static_assert(sizeof(req)==sizeof(KSPIN_CONNECT)+104);
        auto& p=req.pin;
        p.Interface.Set=KSINTERFACESETID_Standard;
        p.Interface.Id=KSINTERFACE_STANDARD_LOOPED_STREAMING;
        p.Medium.Set=KSMEDIUMSETID_Standard;
        p.Medium.Id=KSMEDIUM_STANDARD_DEVIO;
        p.PinId=input?f.inPin:f.outPin;
        p.Priority.PriorityClass=KSPRIORITY_NORMAL;
        auto& d=req.data;
        d.FormatSize=104;
        d.MajorFormat=KSDATAFORMAT_TYPE_AUDIO;
        d.SubFormat=KSDATAFORMAT_SUBTYPE_IEEE_FLOAT;
        d.Specifier=KSDATAFORMAT_SPECIFIER_WAVEFORMATEX;
        auto& a=req.wave.Format;
        a.wFormatTag=WAVE_FORMAT_EXTENSIBLE; a.nChannels=channels; a.nSamplesPerSec=rate;
        a.nBlockAlign=channels*4; a.nAvgBytesPerSec=rate*a.nBlockAlign; a.wBitsPerSample=32; a.cbSize=22;
        req.wave.Samples.wValidBitsPerSample=32;
        req.wave.SubFormat=d.SubFormat;
        p.Priority.PrioritySubClass=1;
        DWORD e=KsCreatePin(f.h,&p,GENERIC_READ|GENERIC_WRITE,&h);
        if(e) throw Error{input?"KS open capture":"KS open render",e};
        BufferRequest request={key(KSPROPSETID_RtAudio,5),nullptr,ULONG(2*frames*channels*4),2};
        property(h,&request,sizeof(request),&buffer,sizeof(buffer),input?"capture buffer":"render buffer");
        if(!buffer.data || buffer.bytes!=request.bytes) throw Error{"KS buffer size",buffer.bytes};
        if(!input) memset(buffer.data,0,buffer.bytes);
        io.h=CreateEventW(nullptr,TRUE,FALSE,nullptr);
        check(io.h,"KS IO event");
        event.h=CreateEventW(nullptr,FALSE,FALSE,nullptr);
        check(event.h,"notification event");
        notify(true);
    }
    void state(KSSTATE s){
        auto k=key(KSPROPSETID_Connection,KSPROPERTY_CONNECTION_STATE,KSPROPERTY_TYPE_SET);
        property(h,&k,sizeof(k),&s,sizeof(s),"pin state");
        status=s;
    }
    void shutdown() noexcept {
        if(h && h!=INVALID_HANDLE_VALUE){
            if(status==KSSTATE_RUN) try {state(KSSTATE_PAUSE);}catch(...){}
            if(status!=KSSTATE_STOP) try {state(KSSTATE_STOP);}catch(...){}
            if(registered) try {notify(false);}catch(...){}
            registered=false; event.close(); io.close();
            close();
        }
        status=KSSTATE_STOP; buffer={};
    }
    ~Pin(){shutdown();}
};
}
