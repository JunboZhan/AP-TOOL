// Native stress test. No signal is generated. No input is written to disk.
#include "asio.cpp"
#include <cstdlib>
static std::atomic<int> swaps;
static void receive(long,long){++swaps;}
int main(int argc,char** argv){
    int ms=argc>1?atoi(argv[1]):900;
    for(int hz:{192000,48000,44100,96000,176400,88200,48000}){
        Driver d;
        if(!d.init(nullptr)){puts(d.error);return 1;}
        if(d.setSampleRate(hz)!=ok)return 2;
        Buffers b[10]={};
        for(int i=0;i<10;i++){b[i].input=i<6;b[i].index=i<6?i:i-6;}
        Callbacks cb={receive,nullptr,nullptr,nullptr};
        int frames=argc>2?atoi(argv[2]):d.minimum();
        if(d.createBuffers(b,10,frames,&cb)!=ok)return 3;
        swaps=0;
        if(d.start()!=ok){puts(d.error);return 4;}
        Sleep(ms);
        d.stop();
        printf("%d Hz %d frames: %d of %.1f, missed %lu, %s\n",hz,frames,swaps.load(),ms*hz/1000./frames,d.missed.load(),d.error);
        if(strcmp(d.error,"OK")||!swaps)return 5;
    }
}
