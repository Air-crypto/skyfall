import Foundation
import simd
import SkyfallSession

extension VisualVolume {
    // Keep one surface under the work. A page, grid, display or volumetric
    // data series can grow out of that surface while the camera changes.
    @discardableResult
    func workspace(_ now: VisualConcept, exhibit: Bool = false) -> V {
        // A performed stage can carry a model into its research notes,
        // browser or worksheet without replacing the subject.
        let study = now.contains(.paper,.bound,.stack,.letter)
        let screen = now.contains(.screen,.frame) && (!study || design.visible <= 1)
        let grid = now.contains(.grid,.time,.chart)
        let series = !now.contains(.time) && (now.contains(.chart) || (now.contains(.comparing) && grid))
        let folded = study && !screen && !grid
        let working = design.step > 0 || !phase.isEmpty
        let surface = V(0,-35,0)
        elevation = screen ? 0.23 : (folded ? 0.67 : 0.52)
        target = V(0,screen || series ? 0 : -18,0)
        group("base",.rise) {
            for j in 0..<18 {
                let v = Double(j)/18, r = 114-12*cos(.pi*v)
                ring(V(0,-43+v*7,0),V(r,0,0),V(0,0,r*0.64),
                     mix(night,blue,0.18+v*0.41),0.8,count:110)
            }
            crate(surface,V(172,5,100),0x607EC6,0.95)
        }
        if screen && !grid {
            display(exhibit:exhibit)
            if has(.sound) && !exhibit { harmonics(at:-36) }
            return V(-33,13,-12)
        } else if grid {
            ledger(series:series,working:working,exhibit:exhibit,calendar:now.contains(.time))
            return V(-39,15,4)
        } else {
            journal(working:working,exhibit:exhibit,using:now)
            return V(-39,10,0)
        }
    }

    // A hinged lid and a shared keyboard. The rows occupy a common
    // plane, so scrolling, focus and opening a tab affect the same object.
    private func display(exhibit: Bool) {
        let hinge = V(0,-31,-34)
        let row = V(1,0,0), column = V(0,0.98,-0.19)
        func local(_ x: Double, _ y: Double) -> V { hinge+row*x+column*y }
        let expanded = exhibit || design.visible > 1 || has(.frame)
        let n = min(5,max(1,design.visible))
        let active = min(n-1,design.focus)
        let width = 134/Double(n)
        group("keys",.trace,.signal,delay:0.08) {
            for j in 0..<5 {
                for i in 0..<15 {
                    let key = V(Double(i-7)*9,-30,Double(j)*8-22)
                    let ink = action == .type && (i+j+design.step)%7==1 ? gold : 0x859EC9
                    for x in [-2.0,0.0,2.0] {
                        point(key+V(x,0,0),ink,0.97,Double(i+15*j)/75)
                        point(key+V(x,0,2.5),ink,0.83,Double(i+15*j)/75)
                    }
                }
            }
            crate(V(0,-31,29),V(42,1,18),0x5B7DAE,0.84)
        }
        group("window",.fold,.quiet,at:hinge,axis:row) {
            curve([local(-83,0),local(-83,97),local(83,97),local(83,0),local(-83,0)],aqua,1.15)
            curve([local(-81,1),local(-81,95),local(81,95),local(81,1)],blue,0.88)
            line(local(-80,83),local(80,83),steel,0.86)
            for j in 0..<3 { point(local(-75+Double(j)*6,90),[ember,gold,mint][j],1.86) }
            for j in 0..<n {
                let x = -54+Double(j)*width
                line(local(x,90),local(x+width*0.85,90),j==active ? bright : 0x5872B9,1.12)
            }
        }
        let shift = action == .scroll ? 9.0 : 0
        group("contents",.trace,.scroll,axis:column,amount:shift,delay:0.17) {
            let lead = 1+((design.step+active)%4)
            if expanded && !exhibit {
                for j in 0..<16 {
                    for i in 0..<26 {
                        let x = Double(i)/25, y = Double(j)/15
                        let profile = 0.45+0.26*sin(6*x+0.26*Double(lead))+0.16*cos(17*x)
                        let color = y < profile ? mix(0x316BDA,mint,0.68*y/profile) : mix(0x263672,violet,y*0.78)
                        if abs(profile-y)>0.05 && (i+j)%2==0 { continue }
                        point(local(-70+76*x,18+53*y),color,1.12,x)
                    }
                }
            }
            let left = expanded ? 18.0 : -65.0
            for j in 0..<8 {
                let y = 72-Double(j)*7.4
                let len = (70-left)*(j%4==0 ? 0.65 : 0.70+0.29*Self.random(j*7))
                let ink = j == lead ? gold : j%4 == 0 ? bright : 0x769DEA
                line(local(left,y),local(left+len,y),ink,j%4==0 ? 1.22 : 0.89)
            }
        }
        if has(.inspecting) || phase.contains(.inspecting) || action == .click {
            loupe(center:local(expanded ? 31 : 14,46)+V(0,0,16),x:row,y:column)
        }
    }

    func loupe(center: V,x: V,y: V) {
        group("focus",.vortex,.seek,at:center,axis:x,amount:35,delay:0.19) {
            let normal = simd_normalize(simd_cross(x,y))
            for i in 0..<3 {
                let c = center+normal*Double(i)
                ring(c,x*19,y*19,i == 2 ? bright : 0x7896D9,1.03,count:47)
            }
            for i in -1...1 {
                let off = (x+y)*Double(i)*1.6
                let toward = x-y
                line(center+off+toward*13.5,center+off+toward*28,accent,1.2,spacing:2.1)
            }
        }
    }

    private func ledger(series: Bool,working: Bool,exhibit: Bool,calendar: Bool) {
        let angle = series ? 0.16 : 0.79
        let foot = V(0,-29,series ? 39 : 34)
        let xAxis = V(1,0,0), yAxis = V(0,sin(angle),-cos(angle))
        let normal = simd_cross(xAxis,yAxis)
        func local(_ x: Double, _ y: Double) -> V { foot+xAxis*x+yAxis*y }
        let cols = calendar ? 7 : 9
        let size = 142.0/Double(cols)
        let rows = calendar ? 5 : 7
        let height = 84/Double(rows)
        group("ledger",.fold,.quiet,at:foot,axis:xAxis) {
            let bottom = local(-77,0)
            curve([bottom,local(77,0),local(77,103),local(-77,103),bottom],blue,1.15)
            for row in 0...rows {
                let y = Double(row)*height+4
                line(local(-71,y),local(71,y),row == rows ? aqua : 0x406BC2,0.84)
            }
            for col in 0...cols {
                let x = -71+Double(col)*size
                line(local(x,4),local(x,88),0x5A83C9,0.81)
            }
            if calendar {
                for i in -5...5 {
                    ring(local(Double(i)*13,102),normal*4,yAxis*6,bright,0.96,count:14)
                }
                for j in 0..<4 {
                    let base = V(0,-29,-50+Double(j))
                    line(local(-77,103),base+V(-77,0,0),indigo,0.7)
                    line(local(77,103),base+V(77,0,0),indigo,0.7)
                }
            }
        }
        if !series {
            group("contents",.trace,.current,delay:0.13) {
                for col in 0..<cols {
                    if exhibit && col < cols/2 { continue }
                    for row in 0..<rows {
                        let f = Double(col)/Double(cols)
                        let x = -71+(Double(col)+0.5)*size
                        let y = 4+(Double(row)+0.5)*height
                        let lit = (col+row*2+design.step)%5 == 0
                        let ink = lit ? (working ? gold : aqua) : steel
                        for i in -1...1 {
                            let z = local(x,y+2*Double(i))+normal
                            line(z-xAxis*size*0.27,z+xAxis*size*0.27,ink,lit ? 1.05 : 0.73,from:f,to:f+0.13)
                        }
                    }
                }
            }
        } else {
            // A non-numeric relief. Never depict generated numbers or
            // dates as a result, even while comparing two applications.
            for j in 0..<(design.comparison || has(.comparing) ? 2 : 1) {
                let tone = j == 0 ? aqua : gold
                group(j == 0 ? "contents" : "profile"+String(j),.rise,.signal,delay:0.07+Double(j)*0.12) {
                    var path = [V]()
                    for k in 0..<8 {
                        let x = exhibit ? 5+Double(k)*9 : -62+Double(k)*17.5
                        let p = local(x,54-Double(j)*33)
                        let h = 12+38*Double(k)/7+16*cos(Double(k)*1.52+Double(j)*1.9)
                        let height = max(10,h)
                        let c = p+V(0,height/2,0)
                        crate(c,V(exhibit ? 6 : 11,height,13),mix(blue,tone,0.4+Double(k)*0.081),1.04,fill:true)
                        path.append(p+V(0,height+10,0))
                    }
                    curve(path,tone,1.07,spacing:2.35)
                }
            }
        }
    }

    private func journal(working: Bool,exhibit: Bool,using now: VisualConcept) {
        let pivot = V(0,-20,0)
        let offset = now.contains(.stack) ? 8 : 3
        func page(_ x: Double,_ z: Double) -> V {
            let f = abs(x)/77
            return V(x,-23+8*sin(.pi*f)+6*f,z)
        }
        group("binding",.rise) {
            for i in 0..<offset {
                let ink = i == offset-1 ? 0xABC8EF : mix(0x203E88,steel,Double(i)/Double(offset))
                let p = V(0,Double(i)-30,0)
                let half = V(78-Double(i%2)*3.5,0,0)
                curve([p-half+V(0,0,-46),p-half+V(0,0,46),p+half+V(0,0,46),p+half+V(0,0,-46)],ink,0.85,spacing:3.6)
            }
            line(V(0,-22,-47),V(0,-22,47),ember,1.2)
        }
        for side in [-1.0,1.0] {
            let identity = side < 0 ? "left" : "contents"
            group(identity,.fold,.quiet,at:pivot,axis:V(0,0,side),delay:side<0 ? 0 : 0.08) {
                for i in 0...25 {
                    let x = side*Double(i)*3
                    for z in [-45.0,45] { point(page(x,z),bright,1.15) }
                    if exhibit && side < 0 { continue }
                    for j in 0..<13 {
                        let u = Double(i)/25
                        let z = -38+Double(j)*6.15
                        let last = 22-Int(Self.random(7*j)*5)
                        let over = working && (j+design.step)%6 == 2 && side == 1
                        if i > 2 && i < last && (j%5 != 4 || i < 12) {
                            let ink = over ? accent : j%5==0 ? aqua : steel
                            point(page(x,z),ink,j%5==0 || over ? 1.22 : 0.86,side>0 ? u : 1-u)
                        }
                    }
                }
                line(page(75*side,-45),page(75*side,45),bright,1.2)
            }
        }
        if now.contains(.letter,.stack,.collecting) || action == .scroll || phase.contains(.collecting) {
            let deck = max(1,min(3,design.visible))
            for i in 0..<deck {
                let theta = 0.27+Double(i)*0.21+0.21*Double(design.focus%2)
                group("leaf"+String(i),.fold,.turn,at:pivot,axis:V(0,0,1),
                      amount:action == .scroll ? 0.95 : 0.29,delay:Double(i)*0.07) {
                    for j in 0...22 {
                        let u = Double(j)/22
                        let a = theta+0.43*sin(.pi*u)
                        let p = pivot+V(66*u*cos(a),66*u*sin(a),0)
                        for k in 0..<24 where j==0 || j==22 || k==0 || k==23 || (j%2==0 && k%2==0) {
                            let ink = (j==22 || k==0 || k==23) ? 0xCCEFFF : 0x3561CB
                            point(p+V(0,0,Double(k)*3.75-43),ink,0.87,u)
                        }
                    }
                }
            }
        } else if now.contains(.marking) || action == .type || phase.contains(.marking) {
            let nib = page(43,21)+V(0,3,0)
            group("pen",.assemble,.seek,at:nib,axis:V(1,0,0),amount:30,delay:0.18) {
                for i in 0...27 {
                    let u = Double(i)/27
                    let r = min(4,30*u)
                    let center = nib+V(16,67,-35)*u
                    ring(center,V(r,0,0),V(0,0.45*r,r),u<0.18 || u>0.84 ? gold : aqua,0.98,count:9)
                }
            }
        } else if now.contains(.inspecting) || phase.contains(.inspecting) {
            loupe(center:V(25,-1,2),x:V(1,0,0),y:V(0,0.22,-0.97))
        }
    }
}
