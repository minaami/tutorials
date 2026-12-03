// SPDX-FileCopyrightText: 2018 Nate Foster
// SPDX-License-Identifier: Apache-2.0
/* -*- P4_16 -*- */
#include <core.p4>
#include <v1model.p4>

const bit<16> TYPE_IPV4 = 0x800; /*IPv4のパケット番号の定義*/

/*************************************************************************
*********************** H E A D E R S  ***********************************
* This program skeleton defines minimal Ethernet and IPv4 headers and    *
* a simple LPM (Longest-Prefix Match) IPv4 forwarding pipeline.          *
* The exercise intentionally leaves TODOs for learners to implement.     *
*************************************************************************/

typedef bit<9>  egressSpec_t;   /* Standard BMv2 uses 9 bits for egress_spec 出口番号*/
typedef bit<48> macAddr_t;      /* Ethernet MAC address＊ */
typedef bit<32> ip4Addr_t;      /* IPv4 address*/

header ethernet_t {
    macAddr_t dstAddr; /*dstination 宛先*/
    macAddr_t srcAddr; /*sorce 送信元*/
    bit<16>   etherType; /*中身の種類*/
}

header ipv4_t {
    bit<4>    version;
    bit<4>    ihl; /*Internet Header Length ヘッダの長さ*/
    bit<8>    diffserv; /*Differentiasted Service 通信の優先度*/
    bit<16>   totalLen; /*Total Length パケット全体の長さ*/
    bit<16>   identification; /*分割された荷物を見分ける番号*/
    bit<3>    flags; /*分割に関する印*/
    bit<13>   fragOffset; /*Fragment Offset 分割された荷物の位置*/
    bit<8>    ttl; /*Time to Live 生存時間*/
    bit<8>    protocol; /*中身の種類(TCP,UDPなど)*/
    bit<16>   hdrChecksum; /*Header Checksum ヘッダの検査用の数字*/
    ip4Addr_t srcAddr; /*Sorce Address 送信元のIPアドレス*/
    ip4Addr_t dstAddr; /*Destination Address 宛先のIPアドレス*/
}

struct metadata {
    /* empty */
}

struct headers {
    ethernet_t   ethernet;
    ipv4_t       ipv4;
}

/*************************************************************************
*********************** P A R S E R  *************************************
* 届いたパケットを「どの順番で、どのヘッダとして読み取るか」を決める部分
* New to P4? A typical parser does this:
*   start -> parse_ethernet
*   parse_ethernet:
*       if etherType == TYPE_IPV4 -> parse_ipv4
*       else accept
*   parse_ipv4 -> accept
* This skeleton leaves the actual states as a TODO to implement later.   *
*************************************************************************/

/*MyParserという名前のParserを定義*/
parser MyParser(packet_in packet, /*入ってきたパケット*/
                out headers hdr, /*パーサが読み取った結果を書き込む先*/
                inout metadata meta, /*メタデータ*/
                inout standard_metadata_t standard_metadata) /*BMv2が用意する標準の情報*/{

    /*読み取りの最初の状態の定義 ToDo*/
    state start {
        /* TODO: add parser logic
         * Suggested outline:
         *   1) Extract Ethernet: packet.extract(hdr.ethernet);
         *   2) If hdr.ethernet.etherType == TYPE_IPV4 -> parse IPv4
         *   3) Otherwise -> transition accept
         */
         packet.extract(hdr.ethernet); /*パケットの先頭からEthernetヘッダを切り出してhdr.ethernetに格納する。切り出した分だけ読み取り位置が後ろに進む*/
         transition select(hdr.ethernet.etherType)/*移動を指定する命令 etherTypeがTYPE_IPV4の時はparse_ipv4へ、それ以外の時はacceptで終了*/{
            TYPE_IPV4: parse_ipv4;
            default: accept;
         }
    }
    
    state parse_ipv4{
        packet.extract(hdr.ipv4); /*Ethernetヘッダの位置からIpv4ヘッダを読み込みhdripv4へ格納する ttlやdstAddrなどが使えるようになる*/
        transition accept; /*Ipv4ヘッダを読み終えたので読み取りを終了する*/
    }
    
}


/*************************************************************************
************   C H E C K S U M    V E R I F I C A T I O N   *************
受信したパケットのチェックサムを検証する場所
*************************************************************************/

control MyVerifyChecksum(inout headers hdr, inout metadata meta) {
    apply {  }
}

/*このブロックは、IPv4 パケットの転送先を決める処理を担当します。
宛先 IP アドレスを見て、どのポートからどの MAC アドレスに送るかを決定します。
この演習の中心部分です。*/

/*************************************************************************
**************  I N G R E S S   P R O C E S S I N G   *******************
* High-level intent:
*   - Do an LPM lookup on IPv4 dstAddr 
　　　　Ipv4の宛先アドレスで最長一致検索を行う
*   - On hit, call ipv4_forward(next-hop MAC, output port) 
　　　　テーブルに一致したらipv4_forwardを呼び、次ホップのMACと出力ポートを渡す
*   - Otherwise, drop or NoAction (as configured)                         *
　　　　一致しなかった場合、dropかNoActionか選べる
*************************************************************************/

control MyIngress(inout headers hdr,/*Parserが抽出したheader*/
                  inout metadata meta,/*ユーザ定義のメタデータ*/
                  inout standard_metadata_t standard_metadata /*スイッチ全体の情報(入力ポート、出力ポートなど)*/) {
                    /*inout は読み書きが可能で変更が呼び出し元に反映される という意味*/

    action drop() /*パケットを廃棄するだけの処理*/{
        mark_to_drop(standard_metadata); /*このパケットを送信対象から外すことを支持する*/
    }

    /*********************************************************************
     * NOTE FOR NEW READERS:
     * 'ipv4_forward(dstAddr, port)' is invoked by table 'ipv4_lpm'.
            ipv4_forward は、P4 プログラム内で直接呼ばれるのではなく、ipv4_lpm テーブルのエントリが一致したときに呼ばれます。
     *
     * The values for 'dstAddr' and 'port' are *action data* supplied by
     * the control plane when it installs entries in 'ipv4_lpm'.
            引数の値は P4 コードには書かれていません。
            コントロールプレーン（simple_switch_CLI など）が、テーブルにエントリを登録するときに決めて渡します。
            P4 コードは「引数を受け取って何をするか」を定義するだけです。
     *
     * They mean:
     *   - dstAddr  => Ethernet destination MAC for the next hop
            次ホップの宛先 MAC アドレス
     *   - port     => output port (ultimately written to standard_metadata.egress_spec)
            出力ポート番号
     *
     * Example (BMv2 simple_switch_CLI):
     *   table_add ipv4_lpm ipv4_forward 10.0.1.1/32 => 00:00:00:00:01:00 1
| 部分                  | 意味 
| table_add ipv4_lpm    | テーブル ipv4_lpm にエントリを追加 |
| ipv4_forward          | 一致時に呼ぶアクション |
| 10.0.1.1/32           | 照合する宛先 IP（/32 なので完全一致） |
| =>                    | 以降がアクションの引数であることを示す区切り |
| 00:00:00:00:01:00     | dstAddr に渡される MAC |
| 1                     | port に渡される出力ポート |
     * which passes MAC=00:00:00:00:01:00 and PORT=1 as action parameters
     * into ipv4_forward(dstAddr, port).
        つまり「宛先 IP が 10.0.1.1 のパケットは、
        MAC 00:00:00:00:01:00 宛てに、ポート 1 から出す」というルールになります。
     *********************************************************************/
    action ipv4_forward(macAddr_t dstAddr, egressSpec_t port) {
        /*
            Action function for forwarding IPv4 packets.

            TODO: Implement the forwarding steps, for example:
              - standard_metadata.egress_spec = port;出力ポートの設定
              - hdr.ethernet.dstAddr = dstAddr;宛先MACの書き換え
              - (optionally) set hdr.ethernet.srcAddr to the switch MAC for 'port'送信元MACの書き換え（任意）
              - adjust IPv4 TTL and checksums as needed TTLの減算
        */
        /*出力ポートの設定*/
        standard_metadata.egress_spec = port;
        
        /*宛先MACアドレスを次ホップのものへ書き換える*/
        hdr.ethernet.dstAddr = dstAddr;

        /*Ipv4のTTLを1減らす*/
        hdr.ipv4.ttl = hdr.ipv4.ttl - 1;

    }

    /*********************************************************************
     * LPM table for IPv4:
     *   - Matches on hdr.ipv4.dstAddr using longest-prefix match (lpm)
            hdr.ipv4.dstAddrを対象に、最長一致（LPM）で照合する
     *   - On hit, calls ipv4_forward with *action data* populated by the
     *     control plane when it installs the table entry.
            ヒットしたときは、テーブルエントリを登録するときにコントロールプレーンが設定した
            アクションデータを使ってipv4_forwardを呼び出す
     *********************************************************************/
    table ipv4_lpm {
        /*key:何を見て照合するか*/
        key = {
            hdr.ipv4.dstAddr: lpm;
        }
        /*actions：実行を許可するアクションの一覧*/
        actions = {
            ipv4_forward;
            drop;
            NoAction;
        }
        size = 1024;/*登録できるエントリの最大数*/
        default_action = NoAction();/*１件も一致しなかったときに実行するアクション*/
    }

    apply {
        /* TODO: fix ingress control logic　Ingressの制御ロジックを修正すること
         *  - Good practice: apply ipv4_lpm only when the IPv4 header is valid, e.g.:
         *      if (hdr.ipv4.isValid()) { ipv4_lpm.apply(); }
                推奨：ipv4_lpm は IPv4 ヘッダが有効な場合だけ適用する。
                例： if (hdr.ipv4.isValid()) { ipv4_lpm.apply(); }
         *    This skeleton currently applies unconditionally for the exercise.
                この骨組みでは、演習のために無条件に適用している。
         */

         /*"apply"について完全には理解できていない*/
         if (hdr.ipv4.isValid()){
            ipv4_lpm.apply();
         }
    }
}

/*************************************************************************
****************  E G R E S S   P R O C E S S I N G   *******************
* Often used for queue marks, mirroring, or post-routing edits.          *
*************************************************************************/

control MyEgress(inout headers hdr,/*ヘッダ情報（ethernet、ipv4）。inout なので変更が後段に反映される*/
                 inout metadata meta,/*ユーザー定義のメタデータ（今回は空の構造体）*/
                 inout standard_metadata_t standard_metadata/*スイッチが管理する情報（出力ポート、パケット長など）*/) {
    apply {  }
    /*ブロックの中身は空です。
    つまり、現在の実装では Egress で何も行わず、
    パケットはそのまま次の段階（ComputeChecksum、Deparser）へ進みます。*/
}

/*************************************************************************
*************   C H E C K S U M    C O M P U T A T I O N   **************
* This block shows how to compute IPv4 header checksum when needed.      *
Pv4 ヘッダのチェックサム（hdrChecksum）を計算し直す
*************************************************************************/

control MyComputeChecksum(inout headers hdr, inout metadata meta) {
     apply {
        update_checksum(
            hdr.ipv4.isValid(),
            { hdr.ipv4.version,
              hdr.ipv4.ihl,
              hdr.ipv4.diffserv,
              hdr.ipv4.totalLen,
              hdr.ipv4.identification,
              hdr.ipv4.flags,
              hdr.ipv4.fragOffset,
              hdr.ipv4.ttl,
              hdr.ipv4.protocol,
              hdr.ipv4.srcAddr,
              hdr.ipv4.dstAddr },
            hdr.ipv4.hdrChecksum,
            HashAlgorithm.csum16);
    }
}


/*************************************************************************
***********************  D E P A R S E R  *******************************
* The deparser serializes headers back onto the packet in order.         *
P4 プログラムの処理を終えたヘッダ情報を、ネットワークに送り出すバイト列に戻す部分です。
Parser の逆の働きをします。
*************************************************************************/

/*metadata が引数にないのは、Deparser がヘッダだけを扱うためです*/
control MyDeparser(packet_out packet, in headers hdr) {
    apply {
        /*
        Typical implementation (left as a TODO for learners):
            packet.emit(hdr.ethernet);
            packet.emit(hdr.ipv4);   // per P4_16 spec, emit appends a header
                                     // only if it is valid; no 'if' needed.
                                    P4_16 仕様では、emit はヘッダが有効な場合にのみ
                                    追加されるため、'if' は不要です。
        */
        packet.emit(hdr.ethernet);
        packet.emit(hdr.ipv4);
    }
}

/*************************************************************************
***********************  S W I T C H  ***********************************
v1model のパイプラインに組み込み、どの順番で実行するかを指定する部分
*************************************************************************/

V1Switch(
MyParser(),
MyVerifyChecksum(),
MyIngress(),
MyEgress(),
MyComputeChecksum(),
MyDeparser()
) main;
