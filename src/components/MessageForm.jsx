import { useState } from 'react'
import Modal from './Modal'
import StickerPicker from './StickerPicker'
import { uploadPhoto, PhotoUploadError } from '../lib/storage'
import { isPhotoLimitError } from '../lib/cards'
import { MAX_CONTENT_LENGTH, MAX_NAME_LENGTH, PHOTOS_FULL_TEXT } from '../lib/constants'

export default function MessageForm({ cardId, photosFull, onClose, onSubmitted }) {
  const [authorName, setAuthorName] = useState('')
  const [content, setContent] = useState('')
  const [photoFile, setPhotoFile] = useState(null)
  const [photoPreview, setPhotoPreview] = useState(null)
  const [stickerId, setStickerId] = useState(null)
  const [stickerColor, setStickerColor] = useState('#c9a97e')
  const [submitting, setSubmitting] = useState(false)
  const [error, setError] = useState('')
  const [limitReached, setLimitReached] = useState(false)
  const noMorePhotos = photosFull || limitReached

  function handlePhotoChange(e) {
    const file = e.target.files?.[0]
    if (!file) return
    setPhotoFile(file)
    setPhotoPreview(URL.createObjectURL(file))
  }

  const trimmedName = authorName.trim()
  const trimmedContent = content.trim()
  const canSubmit = trimmedName && (trimmedContent || photoFile) && !submitting

  async function handleSubmit(e) {
    e.preventDefault()
    if (!trimmedName) {
      setError('請填寫你的姓名')
      return
    }
    if (!trimmedContent && !photoFile) {
      setError('請留下一句話或一張照片')
      return
    }
    setSubmitting(true)
    setError('')
    try {
      let photoUrl = null
      if (photoFile) photoUrl = await uploadPhoto(photoFile, cardId)
      await onSubmitted({
        authorName: trimmedName,
        content: trimmedContent || null,
        photoUrl,
        stickerId,
        stickerColor: stickerId ? stickerColor : null,
      })
    } catch (err) {
      if (isPhotoLimitError(err)) {
        // 填寫期間照片剛好滿了：拿掉照片、保留文字，讓使用者可以直接再送出
        setLimitReached(true)
        setPhotoFile(null)
        setPhotoPreview(null)
        setError('')
      } else {
        setError(err instanceof PhotoUploadError ? err.message : '送出失敗，請稍後再試一次')
      }
      setSubmitting(false)
    }
  }

  return (
    <Modal title="留下祝福" onClose={onClose}>
      <form onSubmit={handleSubmit} className="message-form">
        <label className="field">
          <span className="field__label">你的名字</span>
          <input
            type="text"
            value={authorName}
            onChange={(e) => setAuthorName(e.target.value)}
            maxLength={MAX_NAME_LENGTH}
            placeholder="怎麼稱呼你呢？"
            disabled={submitting}
          />
        </label>

        <label className="field">
          <span className="field__label">想說的話</span>
          <textarea
            value={content}
            onChange={(e) => setContent(e.target.value)}
            maxLength={MAX_CONTENT_LENGTH}
            rows={4}
            placeholder="寫下你的祝福..."
            disabled={submitting}
          />
        </label>

        <label className="field">
          <span className="field__label">附上照片（選填）</span>
          {noMorePhotos ? (
            <span role="status">{PHOTOS_FULL_TEXT}</span>
          ) : (
            <input type="file" accept="image/*" onChange={handlePhotoChange} disabled={submitting} />
          )}
        </label>

        {photoPreview && (
          <div className="message-form__preview">
            <img src={photoPreview} alt="預覽" />
          </div>
        )}

        <div className="field">
          <span className="field__label">加個小貼紙（選填，限一個）</span>
          <StickerPicker selectedId={stickerId} onSelect={setStickerId} />
          {stickerId && (
            <label className="message-form__color-field">
              <span>貼紙顏色</span>
              <input
                type="color"
                value={stickerColor}
                onChange={(e) => setStickerColor(e.target.value)}
                disabled={submitting}
              />
            </label>
          )}
        </div>

        {error && <p className="field__error">{error}</p>}

        <div className="message-form__actions">
          <button type="button" className="btn btn--ghost" onClick={onClose} disabled={submitting}>
            取消
          </button>
          <button type="submit" className="btn btn--primary" disabled={!canSubmit}>
            {submitting && <span className="btn-spinner" aria-hidden="true" />}
            {submitting ? '送出中...' : '送出祝福'}
          </button>
        </div>
      </form>
    </Modal>
  )
}
