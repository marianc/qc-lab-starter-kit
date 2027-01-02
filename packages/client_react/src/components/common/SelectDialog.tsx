import React, { useState, useEffect } from 'react';
import { Dialog, DialogHeader, DialogContent, DialogFooter } from './ui';
import styles from './SelectDialog.module.css';
import type { SelectableItem } from '@/types/models';

interface Props<T extends string | number = number> {
  open: boolean;
  title?: string;
  items: SelectableItem<T>[];
  selectedIds: T[];
  onSave: (selectedIds: T[]) => void;
  onClose: () => void;
  idPrefix?: string;
}

function SelectDialog<T extends string | number = number>({ 
  open, 
  title = "Select Items", 
  items, 
  selectedIds: initialSelectedIds, 
  onSave, 
  onClose, 
  idPrefix = "select-item" 
}: Props<T>) {
  const [selectedIds, setSelectedIds] = useState<T[]>(initialSelectedIds);

  useEffect(() => {
    if (open) {
      setSelectedIds([...initialSelectedIds]);
    }
  }, [open, initialSelectedIds]);

  const handleCheckboxChange = (itemId: T, isChecked: boolean) => {
    if (isChecked) {
      if (!selectedIds.includes(itemId)) {
        setSelectedIds([...selectedIds, itemId]);
      }
    } else {
      setSelectedIds(selectedIds.filter(id => id !== itemId));
    }
  };

  const handleSave = () => {
    onSave(selectedIds);
  };

  return (
    <Dialog open={open} onClose={onClose}>
      <DialogHeader>
        <h3>{title}</h3>
      </DialogHeader>
      <DialogContent>
        <div className={styles.formGroupList}>
          {items.map((item) => (
            <div key={String(item.id)} className={styles.checkboxItem}>
              <input 
                type="checkbox"
                id={`${idPrefix}-${String(item.id)}`}
                checked={selectedIds.includes(item.id)}
                onChange={(e) => handleCheckboxChange(item.id, e.target.checked)}
              />
              <label htmlFor={`${idPrefix}-${String(item.id)}`}>{item.name}</label>
            </div>
          ))}
        </div>
      </DialogContent>
      <DialogFooter>
        <button onClick={handleSave} className="action-button primary">Save</button>
        <button onClick={onClose} className="action-button secondary">Cancel</button>
      </DialogFooter>
    </Dialog>
  );
}

export default SelectDialog;
