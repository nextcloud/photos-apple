// SPDX-FileCopyrightText: 2027 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import Foundation

let capacity = 2048
let batch = 200
let total = 100_000

@inline(never) func original() -> (Double, [Int64], Int) {
    var cache = Dictionary(uniqueKeysWithValues: (0..<capacity).map { (Int64($0), $0) })
    var order = (0..<capacity).map(Int64.init)
    let start = DispatchTime.now().uptimeNanoseconds
    for first in stride(from: capacity, to: capacity + total, by: batch) {
        for index in first..<min(first + batch, capacity + total) {
            let id = Int64(index)
            cache[id] = index
            if let old = order.firstIndex(of: id) { order.remove(at: old) }
            order.append(id)
            while order.count > capacity { cache.removeValue(forKey: order.removeFirst()) }
        }
    }
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    precondition(cache.count == capacity)
    return (elapsed, order, cache.values.reduce(0, +))
}

@inline(never) func batched() -> (Double, [Int64], Int) {
    var cache = Dictionary(uniqueKeysWithValues: (0..<capacity).map { (Int64($0), $0) })
    var order = (0..<capacity).map(Int64.init)
    let start = DispatchTime.now().uptimeNanoseconds
    for first in stride(from: capacity, to: capacity + total, by: batch) {
        for index in first..<min(first + batch, capacity + total) {
            let id = Int64(index)
            if cache.updateValue(index, forKey: id) != nil {
                if let old = order.firstIndex(of: id) { order.remove(at: old) }
            }
            order.append(id)
        }
        let excess = order.count - capacity
        if excess > 0 {
            for id in order.prefix(excess) { cache.removeValue(forKey: id) }
            order.removeFirst(excess)
        }
    }
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    precondition(cache.count == capacity)
    return (elapsed, order, cache.values.reduce(0, +))
}

var oldSamples: [Double] = [], newSamples: [Double] = []
for iteration in 0..<7 {
    let a: (Double, [Int64], Int), b: (Double, [Int64], Int)
    if iteration.isMultiple(of: 2) { a = original(); b = batched() } else { b = batched(); a = original() }
    precondition(a.1 == b.1 && a.2 == b.2)
    if iteration > 0 { oldSamples.append(a.0); newSamples.append(b.0) }
}
func median(_ values: [Double]) -> Double { let s = values.sorted(); return (s[2] + s[3]) / 2 }
print("100,000 new IDs, batches 200, cap 2048, same final cache and LRU")
print("original samples ms:", oldSamples.map { String(format: "%.3f", $0) }.joined(separator: ", "))
print("batched samples ms:", newSamples.map { String(format: "%.3f", $0) }.joined(separator: ", "))
print("original median", median(oldSamples), "ms; batched median", median(newSamples), "ms; ratio", median(oldSamples) / median(newSamples))
