//
//  FSPagerViewLayout.swift
//  FSPagerView
//
//  Created by Wenchao Ding on 20/12/2016.
//  Copyright © 2016 Wenchao Ding. All rights reserved.
//

import UIKit

class FSPagerViewLayout: UICollectionViewLayout {
    
    internal var contentSize: CGSize = .zero
    internal var leadingSpacing: CGFloat = 0
    internal var itemSpacing: CGFloat = 0
    internal var needsReprepare = true
    internal var scrollDirection: FSPagerView.ScrollDirection = .horizontal
    
    open override class var layoutAttributesClass: AnyClass {
        return FSPagerViewLayoutAttributes.self
    }
    
    fileprivate var pagerView: FSPagerView? {
        return self.collectionView?.superview?.superview as? FSPagerView
    }
    
    fileprivate var collectionViewSize: CGSize = .zero
    fileprivate var numberOfSections = 1
    fileprivate var numberOfItems = 0
    fileprivate var actualInteritemSpacing: CGFloat = 0
    fileprivate var actualItemSize: CGSize = .zero
    /// 항목 단위의 스크롤 위치 (contentOffset ÷ itemSpacing, 섹션 포함. 소수 가능).
    /// 크기가 바뀌는 도중에는 UIKit이 오프셋을 여러 번 바꾸므로 오프셋을 직접 믿지 않고,
    /// 안정된 상태에서 기록해 둔 이 값에 새 itemSpacing을 곱해 오프셋을 복원한다.
    fileprivate var scrollPosition: CGFloat?
    /// itemSpacing 변화에 맞춰 환산한 contentOffset. 크기 변경 직후 같은 런루프 동안에만 유효하며,
    /// 그 사이 UIKit이 오프셋을 다시 바꾸면 이 값으로 되돌린다.
    fileprivate var preservedContentOffset: CGPoint?
    fileprivate var preservedToken = 0
    /// 진행 중인 프로그래밍 방식 스크롤(자동 슬라이드, scrollToItem)의 목표 위치 (항목 단위).
    /// 목표를 절대 오프셋이 아닌 항목 단위로 들고 있어야, 애니메이션 도중 itemSpacing이 바뀌어도 같은 항목에 안착시킬 수 있다.
    fileprivate var pendingTargetPosition: CGFloat?
    fileprivate var pendingTargetDeadline: CFTimeInterval = 0
    
    override init() {
        super.init()
    }

    required public init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
    }

    override open func prepare() {
        guard let collectionView = self.collectionView, let pagerView = self.pagerView else {
            return
        }
        guard self.needsReprepare || self.collectionViewSize != collectionView.frame.size else {
            return
        }
        self.needsReprepare = false

        self.collectionViewSize = collectionView.frame.size

        // 값을 다시 계산하기 전의 상태를 기억해 둔다 (스크롤 위치를 보존하기 위함).
        let oldItemSpacing = self.itemSpacing
        let oldNumberOfSections = self.numberOfSections
        let oldNumberOfItems = self.numberOfItems
        let oldScrollDirection = self.scrollDirection

        // Calculate basic parameters/variables
        self.numberOfSections = pagerView.numberOfSections(in: collectionView)
        self.numberOfItems = pagerView.collectionView(collectionView, numberOfItemsInSection: 0)
        self.actualItemSize = {
            var size = pagerView.itemSize
            if size == .zero {
                size = collectionView.frame.size
            }
            return size
        }()
        
        self.actualInteritemSpacing = {
            if let transformer = pagerView.transformer {
                return transformer.proposedInteritemSpacing()
            }
            return pagerView.interitemSpacing
        }()
        self.scrollDirection = pagerView.scrollDirection
        self.leadingSpacing = self.scrollDirection == .horizontal ? (collectionView.frame.width-self.actualItemSize.width)*0.5 : (collectionView.frame.height-self.actualItemSize.height)*0.5
        self.itemSpacing = (self.scrollDirection == .horizontal ? self.actualItemSize.width : self.actualItemSize.height) + self.actualInteritemSpacing
        
        // Calculate and cache contentSize, rather than calculating each time
        self.contentSize = {
            let numberOfItems = self.numberOfItems*self.numberOfSections
            switch self.scrollDirection {
                case .horizontal:
                    var contentSizeWidth: CGFloat = self.leadingSpacing*2 // Leading & trailing spacing
                    contentSizeWidth += CGFloat(numberOfItems-1)*self.actualInteritemSpacing // Interitem spacing
                    contentSizeWidth += CGFloat(numberOfItems)*self.actualItemSize.width // Item sizes
                    let contentSize = CGSize(width: contentSizeWidth, height: collectionView.frame.height)
                    return contentSize
                case .vertical:
                    var contentSizeHeight: CGFloat = self.leadingSpacing*2 // Leading & trailing spacing
                    contentSizeHeight += CGFloat(numberOfItems-1)*self.actualInteritemSpacing // Interitem spacing
                    contentSizeHeight += CGFloat(numberOfItems)*self.actualItemSize.height // Item sizes
                    let contentSize = CGSize(width: collectionView.frame.width, height: contentSizeHeight)
                    return contentSize
            }
        }()

        // 항목의 contentOffset은 항상 `n * itemSpacing`이다 (n은 섹션을 포함한 항목 순번).
        // 따라서 회전 등으로 페이저 크기가 바뀌어 itemSpacing이 달라지면, 기록해 둔 항목 단위 위치에
        // 새 itemSpacing을 곱해서 같은 index가 같은 위치에 오도록 보존한다 (스와이프 도중이라도 동일).
        // 이전 레이아웃이 있고 데이터 구성(항목 수, 섹션 수, 스크롤 방향)이 그대로면 현재 위치를 유지한다.
        // 그렇지 않은 경우(첫 레이아웃, reloadData로 개수 변경, isInfinite 변경 등)에만 위치를 새로 정한다.
        var position: CGFloat?
        var needsReposition = true
        if oldItemSpacing > 0
            && self.itemSpacing > 0
            && oldScrollDirection == self.scrollDirection
            && oldNumberOfSections == self.numberOfSections
            && oldNumberOfItems == self.numberOfItems {
            needsReposition = false
            if self.itemSpacing != oldItemSpacing {
                let offset = self.scrollDirection == .horizontal ? collectionView.contentOffset.x : collectionView.contentOffset.y
                position = self.scrollPosition ?? offset / oldItemSpacing
                // 슬라이드 같은 스크롤 애니메이션이 진행 중이었다면, 그 목표 위치로 이어서 안착시킨다.
                if let target = self.pendingTargetPosition, CACurrentMediaTime() < self.pendingTargetDeadline {
                    position = target
                }
                // 무한 스크롤에서 위치가 가운데 섹션 근처가 아니면 보존하지 않고 가운데 섹션으로 되돌린다
                // (한쪽 끝에 붙어서 반대쪽만 끝이 생기는 것을 막는다).
                if pagerView.isInfinite, self.numberOfItems > 0, self.numberOfSections > 1 {
                    let section = Int(position!) / self.numberOfItems
                    if section < self.numberOfSections/4 || section > self.numberOfSections*3/4 {
                        position = nil
                        needsReposition = true
                    }
                }
            }
            // 간격이 같으면(프레임 크기만 바뀐 경우 등) 오프셋은 `n * itemSpacing` 그대로 맞으므로 건드리지 않는다.
            // 가운데 섹션으로 되돌리면 같은 항목이 다른 IndexPath의 셀로 바뀌어 셀이 새로 만들어진 것처럼 깜빡인다.
        }
        if self.itemSpacing != oldItemSpacing {
            self.pendingTargetPosition = nil
        }
        if let position = position {
            self.rescaleContentOffset(toPosition: position)
        } else if needsReposition {
            self.preservedContentOffset = nil
            if self.itemSpacing != oldItemSpacing {
                // 간격이 바뀐 채 가운데로 되돌리는 경우에도 옛 간격 기준의 진행 중 애니메이션은 멈춘다.
                self.stopProgrammaticScroll()
            }
            self.adjustCollectionViewBounds()
            self.recordScrollPosition()
        }
    }
    
    override open var collectionViewContentSize: CGSize {
        return self.contentSize
    }
    
    override open func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        return true
    }
    
    override open func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        var layoutAttributes = [UICollectionViewLayoutAttributes]()
        guard self.itemSpacing > 0, !rect.isEmpty else {
            return layoutAttributes
        }
        let rect = rect.intersection(CGRect(origin: .zero, size: self.contentSize))
        guard !rect.isEmpty else {
            return layoutAttributes
        }
        // Calculate start position and index of certain rects
        let numberOfItemsBefore = self.scrollDirection == .horizontal ? max(Int((rect.minX-self.leadingSpacing)/self.itemSpacing),0) : max(Int((rect.minY-self.leadingSpacing)/self.itemSpacing),0)
        let startPosition = self.leadingSpacing + CGFloat(numberOfItemsBefore)*self.itemSpacing
        let startIndex = numberOfItemsBefore
        // Create layout attributes
        var itemIndex = startIndex
        
        var origin = startPosition
        let maxPosition = self.scrollDirection == .horizontal ? min(rect.maxX,self.contentSize.width-self.actualItemSize.width-self.leadingSpacing) : min(rect.maxY,self.contentSize.height-self.actualItemSize.height-self.leadingSpacing)
        // https://stackoverflow.com/a/10335601/2398107
        while origin-maxPosition <= max(CGFloat(100.0) * .ulpOfOne * abs(origin+maxPosition), .leastNonzeroMagnitude) {
            let indexPath = IndexPath(item: itemIndex%self.numberOfItems, section: itemIndex/self.numberOfItems)
            let attributes = self.layoutAttributesForItem(at: indexPath) as! FSPagerViewLayoutAttributes
            self.applyTransform(to: attributes, with: self.pagerView?.transformer)
            layoutAttributes.append(attributes)
            itemIndex += 1
            origin += self.itemSpacing
        }
        return layoutAttributes
        
    }
    
    override open func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = FSPagerViewLayoutAttributes(forCellWith: indexPath)
        attributes.indexPath = indexPath
        let frame = self.frame(for: indexPath)
        let center = CGPoint(x: frame.midX, y: frame.midY)
        attributes.center = center
        attributes.size = self.actualItemSize
        return attributes
    }
    
    /// 레이아웃 갱신(크기 변경 등) 중 UIKit이 보존할 contentOffset을 물어보는 지점.
    /// itemSpacing 변화에 맞춰 환산해 둔 오프셋이 있으면 그 값을 돌려준다.
    override open func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint) -> CGPoint {
        return self.preservedContentOffset ?? proposedContentOffset
    }
    
    override open func targetContentOffset(forProposedContentOffset proposedContentOffset: CGPoint, withScrollingVelocity velocity: CGPoint) -> CGPoint {
        guard let collectionView = self.collectionView, let pagerView = self.pagerView else {
            return proposedContentOffset
        }
        var proposedContentOffset = proposedContentOffset
        
        func calculateTargetOffset(by proposedOffset: CGFloat, boundedOffset: CGFloat) -> CGFloat {
            var targetOffset: CGFloat
            if pagerView.decelerationDistance == FSPagerView.automaticDistance {
                if abs(velocity.x) >= 0.3 {
                    let vector: CGFloat = velocity.x >= 0 ? 1.0 : -1.0
                    targetOffset = round(proposedOffset/self.itemSpacing+0.35*vector) * self.itemSpacing // Ceil by 0.15, rather than 0.5
                } else {
                    targetOffset = round(proposedOffset/self.itemSpacing) * self.itemSpacing
                }
            } else {
                let extraDistance = max(pagerView.decelerationDistance-1, 0)
                switch velocity.x {
                case 0.3 ... CGFloat.greatestFiniteMagnitude:
                    targetOffset = ceil(collectionView.contentOffset.x/self.itemSpacing+CGFloat(extraDistance)) * self.itemSpacing
                case -CGFloat.greatestFiniteMagnitude ... -0.3:
                    targetOffset = floor(collectionView.contentOffset.x/self.itemSpacing-CGFloat(extraDistance)) * self.itemSpacing
                default:
                    targetOffset = round(proposedOffset/self.itemSpacing) * self.itemSpacing
                }
            }
            targetOffset = max(0, targetOffset)
            targetOffset = min(boundedOffset, targetOffset)
            return targetOffset
        }
        let proposedContentOffsetX: CGFloat = {
            if self.scrollDirection == .vertical {
                return proposedContentOffset.x
            }
            let boundedOffset = collectionView.contentSize.width-self.itemSpacing
            return calculateTargetOffset(by: proposedContentOffset.x, boundedOffset: boundedOffset)
        }()
        let proposedContentOffsetY: CGFloat = {
            if self.scrollDirection == .horizontal {
                return proposedContentOffset.y
            }
            let boundedOffset = collectionView.contentSize.height-self.itemSpacing
            return calculateTargetOffset(by: proposedContentOffset.y, boundedOffset: boundedOffset)
        }()
        proposedContentOffset = CGPoint(x: proposedContentOffsetX, y: proposedContentOffsetY)
        return proposedContentOffset
    }
    
    // MARK:- Internal functions
    
    internal func forceInvalidate() {
        self.needsReprepare = true
        self.invalidateLayout()
    }
    
    internal func contentOffset(for indexPath: IndexPath) -> CGPoint {
        let origin = self.frame(for: indexPath).origin
        guard let collectionView = self.collectionView else {
            return origin
        }
        let contentOffsetX: CGFloat = {
            if self.scrollDirection == .vertical {
                return 0
            }
            let contentOffsetX = origin.x - (collectionView.frame.width*0.5-self.actualItemSize.width*0.5)
            return contentOffsetX
        }()
        let contentOffsetY: CGFloat = {
            if self.scrollDirection == .horizontal {
                return 0
            }
            let contentOffsetY = origin.y - (collectionView.frame.height*0.5-self.actualItemSize.height*0.5)
            return contentOffsetY
        }()
        let contentOffset = CGPoint(x: contentOffsetX, y: contentOffsetY)
        return contentOffset
    }
    
    internal func frame(for indexPath: IndexPath) -> CGRect {
        let numberOfItems = self.numberOfItems*indexPath.section + indexPath.item
        let originX: CGFloat = {
            if self.scrollDirection == .vertical {
                return (self.collectionView!.frame.width-self.actualItemSize.width)*0.5
            }
            return self.leadingSpacing + CGFloat(numberOfItems)*self.itemSpacing
        }()
        let originY: CGFloat = {
            if self.scrollDirection == .horizontal {
                return (self.collectionView!.frame.height-self.actualItemSize.height)*0.5
            }
            return self.leadingSpacing + CGFloat(numberOfItems)*self.itemSpacing
        }()
        let origin = CGPoint(x: originX, y: originY)
        let frame = CGRect(origin: origin, size: self.actualItemSize)
        return frame
    }
    
    /// 프로그래밍 방식 스크롤 애니메이션을 시작하기 직전에 호출된다. 목표를 항목 단위 위치로 기억해 둔다.
    internal func willAnimateScroll(to contentOffset: CGPoint, duration: TimeInterval) {
        guard self.itemSpacing > 0 else {
            return
        }
        let offset = self.scrollDirection == .horizontal ? contentOffset.x : contentOffset.y
        self.pendingTargetPosition = offset / self.itemSpacing
        self.pendingTargetDeadline = CACurrentMediaTime() + max(duration, 0.5) + 0.5
    }
    
    /// 스크롤 애니메이션이 끝났거나 사용자가 끼어들어서 더 이상 이어갈 목표가 없을 때 호출된다.
    internal func didFinishScrollAnimation() {
        self.pendingTargetPosition = nil
    }
    
    /// 스크롤될 때마다 호출된다. 안정된 상태의 스크롤 위치를 기록하고,
    /// 크기 변경 직후 UIKit이 오프셋을 다시 바꿨다면 환산해 둔 값으로 되돌린다.
    internal func didScroll() {
        guard let collectionView = self.collectionView else {
            return
        }
        if let preserved = self.preservedContentOffset {
            if collectionView.contentOffset != preserved {
                collectionView.contentOffset = preserved
            }
            return
        }
        self.recordScrollPosition()
    }
    
    // MARK:- Private functions

    /// 레이아웃이 현재 크기와 맞는 안정된 상태일 때만 항목 단위 스크롤 위치를 기록한다.
    /// (크기가 바뀌는 중에는 itemSpacing이 이전 값이라 계산이 틀리므로 건너뛴다.)
    fileprivate func recordScrollPosition() {
        guard let collectionView = self.collectionView,
            self.itemSpacing > 0,
            !self.needsReprepare,
            collectionView.frame.size == self.collectionViewSize else {
            return
        }
        let offset = self.scrollDirection == .horizontal ? collectionView.contentOffset.x : collectionView.contentOffset.y
        self.scrollPosition = offset / self.itemSpacing
    }
    
    /// 항목 단위 위치에 새 itemSpacing을 곱해서, 스크롤 방향 축의 contentOffset을 애니메이션 없이 설정한다.
    fileprivate func rescaleContentOffset(toPosition position: CGFloat) {
        guard let collectionView = self.collectionView else {
            return
        }
        var contentOffset = collectionView.contentOffset
        switch self.scrollDirection {
        case .horizontal:
            contentOffset.x = position * self.itemSpacing
        case .vertical:
            contentOffset.y = position * self.itemSpacing
        }
        // UIKit은 크기를 바꾸는 도중 오프셋을 다시 계산하며 값을 덮어쓰므로,
        // 같은 런루프 동안은 didScroll()과 targetContentOffset 훅에서 이 값으로 되돌린다.
        self.scrollPosition = position
        self.preservedContentOffset = contentOffset
        self.preservedToken += 1
        let token = self.preservedToken
        DispatchQueue.main.async { [weak self] in
            if let self = self, self.preservedToken == token {
                self.preservedContentOffset = nil
            }
        }
        // 진행 중인 애니메이션은 옛 간격 기준의 목표 오프셋으로 계속 이동하려 하므로 멈추고, 복원한 오프셋을 설정한다.
        self.stopProgrammaticScroll()
        // 애니메이션 없이 설정하지 않는다: 회전 애니메이션 중에는 오프셋(bounds.origin)도 셀 위치와 같은 애니메이션을 타야
        // 셀이 사라졌다 다시 생기지 않고 자연스럽게 늘어난다.
        collectionView.setContentOffset(contentOffset, animated: false)
        self.pagerView?.syncCurrentIndex()
    }
    
    /// 진행 중인 프로그래밍 방식 스크롤 애니메이션(시스템/커스텀)을 현재 위치에서 멈춘다.
    fileprivate func stopProgrammaticScroll() {
        guard let collectionView = self.collectionView else {
            return
        }
        collectionView.cancelContentOffsetAnimation()
        collectionView.setContentOffset(collectionView.contentOffset, animated: false)
    }
    
    fileprivate func adjustCollectionViewBounds() {
        guard let collectionView = self.collectionView, let pagerView = self.pagerView else {
            return
        }
        let currentIndex = pagerView.currentIndex
        let newIndexPath = IndexPath(item: currentIndex, section: pagerView.isInfinite ? self.numberOfSections/2 : 0)
        let contentOffset = self.contentOffset(for: newIndexPath)
        let newBounds = CGRect(origin: contentOffset, size: collectionView.frame.size)
        collectionView.bounds = newBounds
    }
    
    fileprivate func applyTransform(to attributes: FSPagerViewLayoutAttributes, with transformer: FSPagerViewTransformer?) {
        guard let collectionView = self.collectionView else {
            return
        }
        guard let transformer = transformer else {
            return
        }
        switch self.scrollDirection {
        case .horizontal:
            let ruler = collectionView.bounds.midX
            attributes.position = (attributes.center.x-ruler)/self.itemSpacing
        case .vertical:
            let ruler = collectionView.bounds.midY
            attributes.position = (attributes.center.y-ruler)/self.itemSpacing
        }
        attributes.zIndex = Int(self.numberOfItems)-Int(attributes.position)
        transformer.applyTransform(to: attributes)
    }

}


