import Foundation

// The name in the greeting of QUIC.
//
// The packets are the first ClientHello of a quic connection, protected the
// way a real client protects it: the keys come from the connection id of the
// packet, and the header is masked under the header key. The two versions
// number the packet types and name their keys differently.
//
// Compiled as main.swift by run.sh.

var fails = 0
func t(_ what: String, _ condition: Bool) {
    if condition {
        print("  ok   \(what)")
    } else {
        fails += 1
        print("FAIL \(what)")
    }
}

func hex(_ text: String) -> Data {
    var bytes: [UInt8] = []
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        guard let byte = UInt8(text[index..<next], radix: 16) else { return Data() }
        bytes.append(byte)
        index = next
    }
    return Data(bytes)
}

print("quic initial tests:")

let initialV1 = hex("cf000000010801020304050607080811121314151617180040c2e43ff55ae805769ad46356bbff38b814a43d1270d7481be991eee999b2b6281b45daa6f58d83fbe356528ca9d58e77d8d483a9f8f532f1be888452cf88f553883a75a2d29eaed78858aaa57b60a9fef73d7c19212732ae2f2aa537258e18b52f8d4c8fb74b8d9151173a5d3ba052eb082f3a0c53c1aa39135a9c58387fb26865732c4088627394a09a4b794b469a89c2643c906ba1cf2d77100b0ab347f6538f4bea953c7a63ae333cdf15dcfc58d6076406ffca7570831b4f35ba23498bef885c13")
let initialV2 = hex("d16b3343cf0801020304050607080811121314151617180040c20495bb4cd19ae1ce9874f1b5f6d21890b6309ee56fc0eece0fe22bf8530e651fa24f29f98ff22dd7f63ee71e34188f6a8b021e8a06f663a423c6af01c6700fac7cac3fd487c269c5c976f45a84bf26a5e1638f0037390f31af71e9d865d52c36c8c5242881416a70968a06db8dbdc4ee0c08d1016c5c39e4710ea22e3d4c854081a25fa0478063324d8d52affd81c44546d1a03ef1ea761feee919e40712d94ecf2895eb583507f12bde3bf4e91a9ab8c085f508362522834fe1203cd72e1129eec8")

t("the name of the first packet is read", QUICInitial.serverName(in: initialV1) == "example.com")
t("the name of the second version is read too", QUICInitial.serverName(in: initialV2) == "example.com")
t("something that is not a quic packet has no name",
  QUICInitial.serverName(in: Data("not a packet at all".utf8)) == nil)
t("a packet cut short has no name",
  QUICInitial.serverName(in: initialV1.prefix(40)) == nil)

var changedLast = initialV1
changedLast[changedLast.count - 1] ^= 0xff
t("a packet whose bytes were changed has no name", QUICInitial.serverName(in: changedLast) == nil)

var notInitial = initialV1
notInitial[0] = (notInitial[0] & 0xcf) | 0x20  // another long header type
t("a packet that is not an initial packet has no name", QUICInitial.serverName(in: notInitial) == nil)

// A greeting that is split over several Initial packets, and arrives out of
// order: the pieces are kept until the stream from the first byte is whole.
let splitA = hex("ca000000010801020304050607080811121314151617180040c2733ff50eaa0476dfe86355bafc39bf15a73c1d71d4491ce89ce0e689a3a43b0f50ccb1ed9499e0ff4b4c93a9d58c64d9d583a9ecf532f1ae888a52cf83902be95705ceb7b0cdb8e558aaa57b60a9fef73d7c19212732ae2f2aa537258e18b52f8d4c8fb74b8d9151173a5d3ba052eb082f3a0c53c1aa39135a9c58387fb26865732c4088627394a09a4b794b469a89c2643c906ba1cf2d77100b0ab347f6538f4bea953c7a63ae333cdf15dcfc58d6076406e8e7a803cb142e581c7360ca84ecfb53")
let splitB = hex("c2000000010801020304050607080811121314151617180040c25d3fe103a50b668bf97341aee82da309bb200965c05d10e59ef3e788a3a43b0f50ccb1ed9499e0ff4b4c93a9d58c64d9d583a9ecf532f1ae888a52cf83902be95705ceb7b0cdb8e558aaa57b60a9fef73d7c19212732ae2f2aa537258e18b52f8d4c8fb74b8d9151173a5d3ba052eb082f3a0c53c1aa39135a9c58387fb26865732c4088627394a09a4b794b469a89c2643c906ba1cf2d77100b0ab347f6538f4bea953c7a63ae333cdf15dcfc58d6076406b139e2f678554a9994404b9364227dbc")
let splitC = hex("c6000000010801020304050607080811121314151617180040c2783fd806ab1e769aeb7655affe3aaa63d1577c0cf0276884f1908aec8dc7546250ccb1ed9499e0ff4b4c93a9d58c64d9d583a9ecf532f1ae888a52cf83902be95705ceb7b0cdb8e558aaa57b60a9fef73d7c19212732ae2f2aa537258e18b52f8d4c8fb74b8d9151173a5d3ba052eb082f3a0c53c1aa39135a9c58387fb26865732c4088627394a09a4b794b469a89c2643c906ba1cf2d77100b0ab347f6538f4bea953c7a63ae333cdf15dcfc58d607640607d803b60c4c7e9bf69120902d2b9aac")
var stream = QUICInitial.Stream()
t("the middle piece of a split greeting waits", stream.add(datagram: splitB) == .waiting)
t("the last piece of a split greeting waits too", stream.add(datagram: splitC) == .waiting)
t("the first piece completes the greeting", stream.add(datagram: splitA) == .name("split.example.com"))
t("a repeated piece does not change the answer", stream.add(datagram: splitB) == .name("split.example.com"))

if fails > 0 {
    print("quic initial tests: \(fails) FAIL")
    exit(1)
}
print("quic initial tests: ALL PASS")
