//
//  PlaylistDetailVC.swift
//  Amperfy
//
//  Created by Maximilian Bauer on 09.03.19.
//  Copyright (c) 2019 Maximilian Bauer. All rights reserved.
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program.  If not, see <http://www.gnu.org/licenses/>.
//

import AmperfyKit
import CoreData
import UIKit

// MARK: - PlaylistDetailDiffableDataSource

class PlaylistDetailDiffableDataSource: BasicUITableViewDiffableDataSource {
  var playlist: Playlist!
  var isMoveAllowed = false
  var isEditAllowed = true

  override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
    // Return false if you do not want the item to be re-orderable.
    isMoveAllowed
  }

  override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
    // Return true to be enable swipe
    isEditAllowed
  }

  override func tableView(
    _ tableView: UITableView,
    moveRowAt sourceIndexPath: IndexPath,
    to destinationIndexPath: IndexPath
  ) {
    exectueAfterAnimation {
      self.playlist?.movePlaylistItem(fromIndex: sourceIndexPath.row, to: destinationIndexPath.row)

      guard self.appDelegate.storage.settings.user.isOnlineMode,
            let account = self.playlist.account else { return }
      Task { @MainActor in do {
        try await self.appDelegate.getMeta(account.info).librarySyncer
          .syncUpload(playlistToUpdateOrder: self.playlist)
      } catch {
        self.appDelegate.eventLogger.report(topic: "Playlist Upload Order Update", error: error)
      }}
    }
    super.tableView(tableView, moveRowAt: sourceIndexPath, to: destinationIndexPath)
  }

  override func tableView(
    _ tableView: UITableView,
    commit editingStyle: UITableViewCell.EditingStyle,
    forRowAt indexPath: IndexPath
  ) {
    guard editingStyle == .delete else { return }
    exectueAfterAnimation {
      self.playlist?.remove(at: indexPath.row)
      guard self.appDelegate.storage.settings.user.isOnlineMode,
            let account = self.playlist.account else { return }
      Task { @MainActor in do {
        try await self.appDelegate.getMeta(account.info).librarySyncer.syncUpload(
          playlistToDeleteSong: self.playlist,
          index: indexPath.row
        )
      } catch {
        self.appDelegate.eventLogger.report(topic: "Playlist Upload Entry Remove", error: error)
      }}
    }
    super.tableView(tableView, commit: editingStyle, forRowAt: indexPath)
  }
}

// MARK: - PlaylistDetailVC

class PlaylistDetailVC: SingleSnapshotFetchedResultsTableViewController<PlaylistItemMO> {
  override var sceneTitle: String? { playlist.name }

  private var fetchedResultsController: PlaylistItemsFetchedResultsController!
  let playlist: Playlist

  private var editButton: UIBarButtonItem!
  private var optionsButton: UIBarButtonItem!
  var detailOperationsView: PlaylistArtworkHeader?

  init(account: Account, playlist: Playlist) {
    self.playlist = playlist
    super.init(style: .plain, account: account)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func createDiffableDataSource() -> BasicUITableViewDiffableDataSource {
    let source =
      PlaylistDetailDiffableDataSource(tableView: tableView) { tableView, indexPath, objectID -> UITableViewCell? in
        guard let object = try? self.appDelegate.storage.main.context
          .existingObject(with: objectID),
          let playlistItemMO = object as? PlaylistItemMO
        else {
          return UITableViewCell()
        }
        let playlistItem = PlaylistItem(
          library: self.appDelegate.storage.main.library,
          managedObject: playlistItemMO
        )
        return self.createCell(tableView, forRowAt: indexPath, playlistItem: playlistItem)
      }
    source.playlist = playlist
    return source
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    #if !targetEnvironment(macCatalyst)
      refreshControl = UIRefreshControl()
    #endif

    appDelegate.userStatistics.visited(.playlistDetail)
    fetchedResultsController = PlaylistItemsFetchedResultsController(
      forPlaylist: playlist,
      coreDataCompanion: appDelegate.storage.main,
      isGroupedInAlphabeticSections: false
    )
    singleFetchedResultsController = fetchedResultsController
    singleFetchedResultsController?.delegate = self
    singleFetchedResultsController?.fetch()

    tableView.register(nibName: PlayableTableCell.typeName)
    tableView.rowHeight = 56
    tableView.estimatedRowHeight = 56
    tableView.sectionFooterHeight = 0.0
    tableView.estimatedSectionFooterHeight = 0.0
    tableView.sectionHeaderHeight = 0.0
    tableView.estimatedSectionHeaderHeight = 0.0
    overrideUserInterfaceStyle = .dark
    tableView.backgroundColor = PlaylistArtworkHeader.defaultBackdropColor
    tableView.separatorColor = .white.withAlphaComponent(0.13)
    tableView.separatorInset = UIEdgeInsets(top: 0, left: 76, bottom: 0, right: 20)
    navigationItem.largeTitleDisplayMode = .never
    let appearance = UINavigationBarAppearance()
    appearance.configureWithTransparentBackground()
    appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
    navigationItem.standardAppearance = appearance
    navigationItem.scrollEdgeAppearance = appearance

    // Use a single button, two buttons don't work on catalyst
    editButton = UIBarButtonItem(
      title: "Edit".localized,
      style: .plain,
      target: self,
      action: #selector(openEditView)
    )
    optionsButton = UIBarButtonItem.createOptionsBarButton()
    optionsButton.menu = UIMenu.lazyMenu { [weak self] in
      guard let self else { return [] }
      var actions = EntityPreviewActionBuilder(container: playlist, on: self).createMenuActions()
      if appDelegate.storage.settings.user.isOnlineMode {
        actions.insert(selectSongsForPlaylistAction(account: account, source: playlist) { [weak self] in
          self?.refreshBarButtons()
        }, at: 0)
      }
      return actions
    }

    let header = PlaylistArtworkHeader(playlist: playlist)
    header.playAction = { [weak self] shuffled in
      guard let self else { return }
      let songs = fetchedResultsController.getContextSongs(onlyCachedSongs: appDelegate.storage.settings.user.isOfflineMode) ?? []
      let context = PlayContext(containable: playlist, playables: songs)
      if shuffled { appDelegate.player.playShuffled(context: context) } else { appDelegate.player.play(context: context) }
    }
    header.downloadAction = { [weak self] in self?.downloadPlaylist() }
    header.paletteChanged = { [weak self] color in
      guard let self else { return }
      applyDetailBackgroundColor(color)
    }
    detailOperationsView = header
    tableView.tableHeaderView = header
    header.refresh()
    refreshControl?.addTarget(
      self,
      action: #selector(Self.handleRefresh),
      for: UIControl.Event.valueChanged
    )

    snapshotDidChange = { [weak self] in self?.detailOperationsView?.refresh() }

    containableAtIndexPathCallback = { indexPath in
      self.fetchedResultsController.getWrappedEntity(at: indexPath).playable
    }
    playlistSelectionRow = { [weak self] indexPath in
      guard let self,
            let id = diffableDataSource?.itemIdentifier(for: indexPath),
            let item = (try? appDelegate.storage.main.context.existingObject(with: id)) as? PlaylistItemMO
      else { return nil }
      return Self.selectionRow(for: item)
    }
    playlistSelectionRows = { [weak self] in
      self?.fetchedResultsController.fetchedObjects?.compactMap { Self.selectionRow(for: $0) } ?? []
    }
    playContextAtIndexPathCallback = { indexPath in
      self.convertIndexPathToPlayContext(songIndexPath: indexPath)
    }
    swipeCallback = { indexPath, completionHandler in
      let playlistItem = self.fetchedResultsController.getWrappedEntity(at: indexPath)
      let playContext = self.convertIndexPathToPlayContext(songIndexPath: indexPath)
      completionHandler(SwipeActionContext(
        containable: playlistItem.playable,
        playContext: playContext
      ))
    }
  }

  private static func selectionRow(for item: PlaylistItemMO) -> PlaylistSelectionRow? {
    guard !item.isDeleted, let song = item.playable as? SongMO, !song.isDeleted else { return nil }
    return (item.objectID, Song(managedObject: song))
  }

  var scrollCompatibleZoomOptions: UIViewController.Transition.ZoomOptions {
    let options = UIViewController.Transition.ZoomOptions()
    // Vertical drags belong to the list and pull-to-refresh. Allow the native
    // horizontal back gesture without starting a competing zoom dismissal.
    options.interactiveDismissShouldBegin = { context in
      abs(context.velocity.dx) > abs(context.velocity.dy)
    }
    return options
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard let header = detailOperationsView else { return }
    let size = CGSize(width: tableView.bounds.width, height: header.preferredHeight(width: tableView.bounds.width))
    if header.frame.size != size {
      header.frame.size = size
      tableView.tableHeaderView = header
    }
    updateNavigationTitle()
  }

  override func scrollViewDidScroll(_ scrollView: UIScrollView) {
    updateNavigationTitle()
  }

  private func updateNavigationTitle() {
    let headerHeight = detailOperationsView?.frame.height ?? 0
    let collapsed = headerHeight > 0 && tableView.contentOffset.y + tableView.adjustedContentInset.top > headerHeight - 80
    // nil falls back to the controller title, duplicating the header title.
    // Avoid rebuilding navigation contents for every scroll event.
    let title = collapsed ? playlist.name : ""
    if navigationItem.title != title { navigationItem.title = title }
  }

  private func downloadPlaylist() {
    guard appDelegate.storage.settings.user.isOnlineMode else { return }
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await playlist.fetch(storage: appDelegate.storage,
          librarySyncer: appDelegate.getMeta(account.info).librarySyncer,
          playableDownloadManager: appDelegate.getMeta(account.info).playableDownloadManager)
        appDelegate.getMeta(account.info).playableDownloadManager.download(objects: playlist.playables.filter { $0.isDownloadAvailable && !$0.isCached })
        detailOperationsView?.refresh()
      } catch { appDelegate.eventLogger.report(topic: "Playlist Download", error: error) }
    }
  }

  override func viewIsAppearing(_ animated: Bool) {
    super.viewIsAppearing(animated)
    extendSafeAreaToAccountForMiniPlayer()
    if appDelegate.storage.settings.user.isOfflineMode {
      tableView.isEditing = false
    }
    refreshBarButtons()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    Task { @MainActor in
      do {
        try await playlist.fetch(
          storage: self.appDelegate.storage,
          librarySyncer: self.appDelegate.getMeta(self.account.info).librarySyncer,
          playableDownloadManager: self.appDelegate.getMeta(self.account.info)
            .playableDownloadManager
        )
      } catch {
        self.appDelegate.eventLogger.report(topic: "Playlist Sync", error: error)
      }
      self.detailOperationsView?.refresh()
    }
  }

  func refreshBarButtons() {
    guard !isSelectingPlaylistSongs else { return }
    var edititingBarButton: UIBarButtonItem? = nil

    if appDelegate.storage.settings.user.isOnlineMode {
      edititingBarButton = editButton
      edititingBarButton?.title = "Edit".localized
      edititingBarButton?.style = .plain
      if playlist.isSmartPlaylist {
        edititingBarButton?.isEnabled = false
      }
    }

    navigationItem.rightBarButtonItems = [optionsButton, edititingBarButton].compactMap { $0 }
  }

  func convertIndexPathToPlayContext(songIndexPath: IndexPath) -> PlayContext? {
    guard let songs = fetchedResultsController
      .getContextSongs(onlyCachedSongs: appDelegate.storage.settings.user.isOfflineMode)
    else { return nil }
    return PlayContext(containable: playlist, index: songIndexPath.row, playables: songs)
  }

  func convertCellViewToPlayContext(cell: UITableViewCell) -> PlayContext? {
    guard let indexPath = tableView.indexPath(for: cell)
    else { return nil }
    return convertIndexPathToPlayContext(songIndexPath: IndexPath(row: indexPath.row, section: 0))
  }

  @objc
  private func openEditView(sender: UIBarButtonItem) {
    let playlistDetailVC = AppStoryboard.Main.segueToPlaylistEdit(
      account: account,
      playlist: playlist
    )
    let playlistDetailNav = UINavigationController(rootViewController: playlistDetailVC)
    playlistDetailVC.onDoneCB = {
      self.detailOperationsView?.refresh()
      self.tableView.reloadData()
    }
    present(playlistDetailNav, animated: true, completion: nil)
  }

  func createCell(
    _ tableView: UITableView,
    forRowAt indexPath: IndexPath,
    playlistItem: PlaylistItem
  )
    -> UITableViewCell {
    let cell: PlayableTableCell = dequeueCell(for: tableView, at: indexPath)
    if let song = playlistItem.playable.asSong {
      displayPlaylistSelectionCell(
        cell,
        song: song,
        rowID: playlistItem.objectID,
        playContext: convertCellViewToPlayContext
      )
    }
    return cell
  }

  override func updateSearchResults(for searchController: UISearchController) {
    fetchedResultsController
      .search(onlyCachedSongs: appDelegate.storage.settings.user.isOfflineMode)
    tableView.reloadData()
  }

  @objc
  func handleRefresh(refreshControl: UIRefreshControl) {
    Task { @MainActor in
      do {
        try await self.appDelegate.getMeta(self.account.info).librarySyncer
          .syncDown(playlist: playlist)
      } catch {
        self.appDelegate.eventLogger.report(topic: "Playlist Sync", error: error)
      }
      self.detailOperationsView?.refresh()
      self.refreshControl?.endRefreshing()
    }
  }
}


@MainActor
final class PlaylistArtworkHeader: UIView {
  private static let backdropBase: CGFloat = 0.12
  static let defaultBackdropColor = UIColor(white: backdropBase, alpha: 1)

  let artwork = EntityImageView(frame: .zero)
  private let nameLabel = UILabel()
  private let subtitle = UILabel()
  private let playButton = UIButton(type: .system)
  private let shuffleButton = UIButton(type: .system)
  private let downloadButton = UIButton(type: .system)
  private let playlist: Playlist
  private var paletteTask: Task<Void, Never>?
  private var paletteKey: String?
  var playAction: ((Bool) -> Void)?
  var downloadAction: (() -> Void)?
  var paletteChanged: ((UIColor) -> Void)?

  init(playlist: Playlist) {
    self.playlist = playlist
    super.init(frame: .zero)
    NotificationCenter.default.addObserver(self, selector: #selector(downloadFinished(_:)),
      name: .downloadFinishedSuccess, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(refreshVisibleHeader),
      name: UIApplication.didBecomeActiveNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(stopPaletteWork),
      name: UIApplication.willResignActiveNotification, object: nil)
    [artwork, nameLabel, subtitle, playButton, shuffleButton, downloadButton].forEach { addSubview($0) }
    artwork.accessibilityIdentifier = "playlist-header-artwork"
    artwork.imageContentMode = .scaleAspectFit
    nameLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold))
    nameLabel.textAlignment = .center
    nameLabel.textColor = .white
    nameLabel.numberOfLines = 2
    nameLabel.adjustsFontForContentSizeCategory = true
    subtitle.font = .preferredFont(forTextStyle: .body)
    subtitle.textAlignment = .center
    subtitle.textColor = .white.withAlphaComponent(0.75)
    var play = UIButton.Configuration.filled()
    play.title = "Play".localized
    play.image = UIImage(systemName: "play.fill")
    play.imagePadding = 6
    play.baseForegroundColor = .black
    play.baseBackgroundColor = .white
    play.cornerStyle = .capsule
    playButton.configuration = play
    playButton.addAction(UIAction { [weak self] _ in self?.playAction?(false) }, for: .touchUpInside)
    for (button, symbol, label) in [(shuffleButton, "shuffle", "Shuffle"), (downloadButton, "arrow.down", "Download")] {
      var config = UIButton.Configuration.filled()
      config.image = UIImage(systemName: symbol)
      config.baseForegroundColor = .white
      config.baseBackgroundColor = .white.withAlphaComponent(0.12)
      config.cornerStyle = .capsule
      button.configuration = config
      button.accessibilityLabel = label.localized
    }
    shuffleButton.addAction(UIAction { [weak self] _ in self?.playAction?(true) }, for: .touchUpInside)
    downloadButton.addAction(UIAction { [weak self] _ in self?.downloadAction?() }, for: .touchUpInside)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  @objc private func stopPaletteWork() { paletteTask?.cancel(); paletteTask = nil; paletteKey = nil }
  @objc private func refreshVisibleHeader() {
    if window != nil, UIApplication.shared.applicationState == .active { refresh() }
  }
  @objc private func downloadFinished(_ note: Notification) {
    guard let download = DownloadNotification.fromNotification(note),
          download.id == playlist.artwork?.uniqueID ||
            playlist.playables.contains(where: { $0.uniqueID == download.id || $0.artwork?.uniqueID == download.id }) else { return }
    refreshVisibleHeader()
  }
  private func artworkSide(width: CGFloat) -> CGFloat { min(340, width * 0.694) }
  private func titleHeight(width: CGFloat) -> CGFloat {
    max(28, nameLabel.sizeThatFits(CGSize(width: max(1, width - 48), height: 100)).height)
  }
  func preferredHeight(width: CGFloat) -> CGFloat {
    12 + artworkSide(width: width) + 20 + titleHeight(width: width) + 26 + 16 + 44 + 22
  }
  func refresh() {
    guard UIApplication.shared.applicationState == .active else { return }
    let settings = appDelegate.storage.settings.accounts.getSetting(playlist.account?.info).read
    artwork.display(theme: settings.themePreference, container: playlist, cornerRadius: .small)
    nameLabel.text = playlist.name
    // The server model has no playlist owner field; don't invent an owner.
    subtitle.text = CommonString.songs(playlist.songCount)
    playButton.isEnabled = playlist.songCount > 0
    shuffleButton.isEnabled = playButton.isEnabled
    downloadButton.isEnabled = appDelegate.storage.settings.user.isOnlineMode && !playlist.isCached
    downloadButton.configuration?.image = UIImage(systemName: playlist.isCached ? "checkmark" : "arrow.down")
    downloadButton.accessibilityLabel = playlist.isCached ? "Downloaded".localized : "Download".localized
    setNeedsLayout()
    let path = playlist.artwork?.imagePath ?? playlist.artworkItems.lazy.compactMap {
      $0.playable.imagePath(setting: settings.artworkDisplayPreference)
    }.first
    guard let path else {
      stopPaletteWork()
      paletteChanged?(Self.defaultBackdropColor)
      return
    }
    guard path != paletteKey else { return }
    stopPaletteWork()
    paletteKey = path
    if let colors = LibraryEntityImage.initialArtworkPalette(at: path) {
      applyPalette(colors)
      return
    }
    paletteTask = Task { @MainActor [weak self] in
      let colors = await LibraryEntityImage.loadArtworkPalette(at: path)
      guard let self, !Task.isCancelled, paletteKey == path else { return }
      paletteTask = nil
      applyPalette(colors)
    }
  }
  private func applyPalette(_ colors: [UIColor]) {
    for color in colors {
      var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
      guard color.getRed(&red, green: &green, blue: &blue, alpha: nil),
            max(red, green, blue) >= 0.20 else { continue }
      paletteChanged?(UIColor(
        red: Self.backdropBase + red * 0.28,
        green: Self.backdropBase + green * 0.28,
        blue: Self.backdropBase + blue * 0.28,
        alpha: 1
      ))
      return
    }
    paletteChanged?(Self.defaultBackdropColor)
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    let width = bounds.width, side = artworkSide(width: bounds.width)
    artwork.frame = CGRect(x: (width-side)/2, y: 12, width: side, height: side)
    let titleY = artwork.frame.maxY + 20, height = titleHeight(width: width)
    nameLabel.frame = CGRect(x: 24, y: titleY, width: width-48, height: height)
    subtitle.frame = CGRect(x: 24, y: nameLabel.frame.maxY, width: width-48, height: 26)
    let y = subtitle.frame.maxY + 16, playWidth = min(156, width * 0.365)
    playButton.frame = CGRect(x: (width-playWidth)/2, y: y, width: playWidth, height: 44)
    shuffleButton.frame = CGRect(x: playButton.frame.minX-58, y: y, width: 44, height: 44)
    downloadButton.frame = CGRect(x: playButton.frame.maxX+14, y: y, width: 44, height: 44)
  }
}
